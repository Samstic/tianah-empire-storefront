# TIANAH EMPIRE — Phase 2, Step 4A: Database Migration Review & Implementation Plan

> **Document Status**: Phase 2, Step 4A Planning & Architecture Review (Awaiting Owner Review & Explicit Approval)  
> **Execution Status**: **PLANNING ONLY — ZERO SQL EXECUTED, ZERO MIGRATIONS CREATED, ZERO SUPABASE OBJECTS MODIFIED**  
> **Source of Truth**: `TIANAH_EMPIRE_ARCHITECTURE.md`, `docs/architecture.md`, `docs/database-schema.md`, `docs/security-and-rls.md`, `docs/workflows-and-migrations.md`, and `docs/ai-coding-rules.md`  
> **Workspace Foundation Verified**: Next.js `16.5.1` App Router, React `19.3.1`, TypeScript `5.8.3` (`strict: true`, `noUncheckedIndexedAccess: true`), Tailwind CSS `4.3.5`, Zod `4.6.7`, `@supabase/ssr` `0.12.7`, `@supabase/supabase-js` `2.120.0`, `server-only` `0.0.1`  
> **Current Database State**: Independently owned Supabase project verified via read-only connectivity check (`GET /auth/v1/settings` → `200 OK`). No `supabase/config.toml`, `supabase/migrations/`, `supabase/seed.sql`, `src/types/database.ts`, tables, policies, functions, triggers, or Storage buckets exist yet.

---

## Notice on SQL Examples in This Document

Every SQL block in this document is **PROPOSED SQL — NOT EXECUTED**. Nothing in this document has been run against PostgreSQL or Supabase, and no `supabase/migrations/*.sql` files have been created yet. Execution begins only after formal owner approval in **Phase 2, Step 4B**.

---

## 1. Complete Proposed Database Schema (`public` Schema — 22 Tables)

### 1.1 Global Schema & Domain Conventions
- **Schema**: `public` in TIANAH EMPIRE's independently owned Supabase PostgreSQL database.
- **Primary Keys**: `uuid DEFAULT gen_random_uuid()`.
- **Currency (NGN Only)**: All monetary columns use integer minor units (**kobo**, `*_minor integer`) paired with `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`. Floating-point currency types (`float`, `numeric` for prices, `real`) are strictly prohibited.
- **No Auto-Invented Pricing**: Catalog items store listed NGN prices; negotiated prices and delivery fees remain `NULL` or unconfirmed until explicitly recorded by an admin in `agreement_versions` and confirmed by the customer.
- **Measurement Units (Inches Only)**: Custom body measurements strictly enforce inches (`measurement_unit text NOT NULL DEFAULT 'in' CHECK (measurement_unit = 'in')`).
- **Timestamps**: `timestamptz NOT NULL DEFAULT now()`; `updated_at` maintained by `public.set_updated_at()`.
- **Format Standards**:
  - E.164 WhatsApp number regex: `^\+[1-9][0-9]{7,14}$`
  - Email format regex: `^[^@\s]+@[^@\s]+\.[^@\s]+$`

### 1.2 Entity-Relationship Summary

```text
auth.users ──(1:1)──▶ profiles ──(1:N)──▶ customer_measurements (inches only)
                         │
                         ├──(0..1:N)──▶ orders (guest-capable thrift orders)
                         │                ├──(1:N)──▶ order_items ──(N:1 RESTRICT)──▶ products ◀──(N:1 SET NULL)── categories
                         │                ├──(1:N)──▶ inventory_reservations (24h fixed hold)   └──(1:N CASCADE)──▶ product_images
                         │                ├──(1:N)──▶ order_access_tokens (SHA-256)
                         │                ├──(1:N)──▶ order_recovery_challenges (WhatsApp OTP)
                         │                ├──(1:N RESTRICT)──▶ thrift_return_requests ──(1:N CASCADE)──▶ thrift_return_evidence
                         │                └──(1:0..1)──▶ agreements*
                         │
                         └──(1:N RESTRICT)──▶ custom_requests (registration mandatory)
                                                  ├──(1:N CASCADE)──▶ custom_request_attachments
                                                  └──(1:0..1)──▶ agreements*

*Exclusive Parent Arc (order_id XOR custom_request_id):
  agreements ──(1:N CASCADE)──▶ agreement_versions (immutable) ──(1:N CASCADE)──▶ payment_schedule_items
  payments   ──(N:1 RESTRICT)──▶ agreement_versions (+ optional composite FK to payment_schedule_items)
  deliveries ──(N:1 RESTRICT)──▶ agreement_versions (stamps delivered_at / collected_at)
  communication_logs (order_id XOR custom_request_id; append-only)
  notification_logs  (order_id / custom_request_id / profile_id)
  admin_audit_logs   (actor_id -> profiles RESTRICT; append-only)
```

---

### 1.3 Table-by-Table Specification

#### 1.3.1 `profiles`
- **Purpose**: 1:1 user profile mirrored from `auth.users`, storing customer contact channels, active notification preference, and role (`customer` | `admin`).

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | — | `PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE` | Supabase Auth UID |
| `full_name` | `text` | `NOT NULL` | — | — | Populated on signup |
| `email` | `text` | `NULL` | `NULL` | `CHECK (email IS NULL OR email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$')` | Mirrored from Auth; protected against clearing while active custom requests rely on it |
| `phone` | `text` | `NULL` | `NULL` | — | Optional phone number |
| `whatsapp_number` | `text` | `NULL` | `NULL` | `CHECK (whatsapp_number IS NULL OR whatsapp_number ~ '^\+[1-9][0-9]{7,14}$')` | Protected against clearing while active custom requests rely on it |
| `notification_preference` | `text` | `NULL` | `NULL` | `CHECK (notification_preference IS NULL OR notification_preference IN ('whatsapp_only', 'email_only', 'both'))` | **No default**; customer actively selects |
| `role` | `text` | `NOT NULL` | `'customer'` | `CHECK (role IN ('customer', 'admin'))` | Immutable to clients via RLS + `prevent_role_escalation` trigger |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |
| `updated_at` | `timestamptz` | `NOT NULL` | `now()` | — | Maintained by `set_updated_at()` |

- **Indexes**: `idx_profiles_role ON public.profiles (role)`

---

#### 1.3.2 `customer_measurements`
- **Purpose**: Saved custom garment measurement profiles for registered customers, strictly in inches (`in`).

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `customer_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.profiles(id) ON DELETE CASCADE` | Owner profile |
| `label` | `text` | `NOT NULL` | `'Primary'` | — | E.g., `"Bridal Fitting"` |
| `measurement_unit` | `text` | `NOT NULL` | `'in'` | `CHECK (measurement_unit = 'in')` | Inches enforced |
| `measurements_in` | `jsonb` | `NOT NULL` | — | `CHECK (jsonb_typeof(measurements_in) = 'object' AND measurements_in <> '{}'::jsonb)` *(recommended hardening)* | Bust, waist, hip, shoulder, length, etc. in inches |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |
| `updated_at` | `timestamptz` | `NOT NULL` | `now()` | — | Maintained by `set_updated_at()` |

- **Indexes**: `idx_customer_measurements_customer ON public.customer_measurements (customer_id)`

---

#### 1.3.3 `categories`
- **Purpose**: Storefront product categorization for curated thrift and ready-to-wear listings.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `name` | `text` | `NOT NULL` | — | — | |
| `slug` | `text` | `NOT NULL` | — | `UNIQUE` | |
| `description` | `text` | `NULL` | `NULL` | — | |
| `sort_order` | `integer` | `NOT NULL` | `0` | — | |
| `is_active` | `boolean` | `NOT NULL` | `true` | — | |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |

- **Indexes**: `UNIQUE (slug)`, `idx_categories_active_sort ON public.categories (is_active, sort_order)`

---

#### 1.3.4 `products`
- **Purpose**: Curated thrift (`is_one_of_one = true`) and ready-to-wear inventory, tracking physical on-hand sellable stock (`stock_quantity`).

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `category_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.categories(id) ON DELETE SET NULL` | |
| `title` | `text` | `NOT NULL` | — | — | |
| `slug` | `text` | `NOT NULL` | — | `UNIQUE` | |
| `description` | `text` | `NOT NULL` | — | — | Snapshotted onto `order_items` on checkout |
| `product_type` | `text` | `NOT NULL` | — | `CHECK (product_type IN ('thrift', 'ready_to_wear'))` | |
| `condition_grade` | `text` | `NULL` | `NULL` | `CHECK (condition_grade IS NULL OR condition_grade IN ('new_with_tags', 'mint', 'gently_used', 'vintage_fair'))` | Required when `product_type = 'thrift'` |
| `size_label` | `text` | `NOT NULL` | — | — | |
| `garment_measurements_in` | `jsonb` | `NOT NULL` | `'{}'::jsonb` | `CHECK (jsonb_typeof(garment_measurements_in) = 'object')` | Flat garment dimensions |
| `listed_price_minor` | `integer` | `NOT NULL` | — | `CHECK (listed_price_minor > 0)` | NGN kobo |
| `currency` | `text` | `NOT NULL` | `'NGN'` | `CHECK (currency = 'NGN')` | |
| `is_one_of_one` | `boolean` | `NOT NULL` | `true` | — | |
| `stock_quantity` | `integer` | `NOT NULL` | `1` | `CHECK (stock_quantity >= 0)` | **Authoritative physical on-hand sellable stock**; decremented only upon `'converted'` verified payment |
| `status` | `text` | `NOT NULL` | `'draft'` | `CHECK (status IN ('draft', 'active', 'reserved', 'sold', 'archived'))` | One-of-one shifts `'active'`→`'reserved'` while held; multi-stock stays `'active'` until `stock_quantity = 0` |
| `published_at` | `timestamptz` | `NULL` | `NULL` | — | |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |
| `updated_at` | `timestamptz` | `NOT NULL` | `now()` | — | Maintained by `set_updated_at()` |

- **Table-Level Constraints**:
  - `CHECK (product_type <> 'thrift' OR condition_grade IS NOT NULL)`
  - `CHECK (NOT is_one_of_one OR stock_quantity <= 1)`
- **Indexes**:
  - `UNIQUE (slug)`
  - Partial: `idx_products_active_catalog ON public.products (category_id, created_at DESC) WHERE status = 'active'`
  - `idx_products_status ON public.products (status, updated_at DESC)`

---

#### 1.3.5 `product_images`
- **Purpose**: Publicly readable catalog photos in `product-media` with strictly one primary image per product.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `product_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.products(id) ON DELETE CASCADE` | |
| `storage_path` | `text` | `NOT NULL` | — | — | Path inside public `product-media` bucket |
| `alt_text` | `text` | `NULL` | `NULL` | — | |
| `sort_order` | `integer` | `NOT NULL` | `0` | — | |
| `is_primary` | `boolean` | `NOT NULL` | `false` | — | |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |

- **Indexes**:
  - Partial unique: `uq_product_primary_image ON public.product_images (product_id) WHERE is_primary = true`
  - `idx_product_images_product ON public.product_images (product_id, sort_order)`

---

#### 1.3.6 `orders`
- **Purpose**: Guest-capable thrift order requests with fixed 24-hour reservation deadlines, mandatory returns-policy acknowledgment, and explicit notification preference.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `order_number` | `text` | `NOT NULL` | — | `UNIQUE` | Format `TE-ORD-YYYYMMDD-XXXX` |
| `customer_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.profiles(id) ON DELETE SET NULL` | Nullable for guest orders |
| `customer_name` | `text` | `NOT NULL` | — | — | |
| `customer_email` | `text` | `NULL` | `NULL` | `CHECK (customer_email IS NULL OR customer_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$')` | Required when `notification_preference IN ('email_only', 'both')` |
| `customer_whatsapp` | `text` | `NOT NULL` | — | `CHECK (customer_whatsapp ~ '^\+[1-9][0-9]{7,14}$')` | Required E.164 WhatsApp for coordination & OTP recovery |
| `notification_preference` | `text` | `NOT NULL` | — *(No SQL default)* | `CHECK (notification_preference IN ('whatsapp_only', 'email_only', 'both'))` | Active customer choice |
| `requested_fulfilment_preference` | `text` | `NOT NULL` | `'delivery'` | `CHECK (requested_fulfilment_preference IN ('delivery', 'pickup'))` | Initial preference before WhatsApp agreement |
| `delivery_address` | `jsonb` | `NULL` | `NULL` | `CHECK (delivery_address IS NULL OR jsonb_typeof(delivery_address) = 'object')` | Private; never placed in `wa.me` URLs |
| `listed_subtotal_minor` | `integer` | `NOT NULL` | — | `CHECK (listed_subtotal_minor > 0)` | Sum of listed prices at creation |
| `agreed_total_minor` | `integer` | `NULL` | `NULL` | `CHECK (agreed_total_minor IS NULL OR agreed_total_minor >= 0)` | Populated on agreement confirmation |
| `currency` | `text` | `NOT NULL` | `'NGN'` | `CHECK (currency = 'NGN')` | |
| `reservation_expires_at` | `timestamptz` | `NOT NULL` | — | `CHECK (reservation_expires_at = created_at + interval '24 hours')` | Immutable non-extendable 24h deadline |
| `expired_at` | `timestamptz` | `NULL` | `NULL` | — | Populated on automatic 24h expiry |
| `status` | `text` | `NOT NULL` | `'pending_whatsapp'` | `CHECK (status IN ('pending_whatsapp', 'negotiating', 'agreement_pending', 'agreement_confirmed', 'payment_pending', 'payment_verified', 'in_fulfilment', 'dispatched', 'ready_for_pickup', 'completed', 'expired', 'cancelled'))` | |
| `whatsapp_handoff_at` | `timestamptz` | `NULL` | `NULL` | — | Audit log timestamp only |
| `returns_policy_acknowledged_at` | `timestamptz` | `NOT NULL` | — | — | Proves pre-order policy display & consent |
| `customer_notes` | `text` | `NULL` | `NULL` | — | |
| `admin_notes` | `text` | `NULL` | `NULL` | — | Staff-only internal notes |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |
| `updated_at` | `timestamptz` | `NOT NULL` | `now()` | — | Maintained by `set_updated_at()` |

- **Table-Level Constraints**:
  - `CHECK (status <> 'expired' OR expired_at IS NOT NULL)`
  - `CHECK (notification_preference <> 'whatsapp_only' OR customer_whatsapp ~ '^\+[1-9][0-9]{7,14}$')`
  - `CHECK (notification_preference NOT IN ('email_only', 'both') OR (customer_email IS NOT NULL AND customer_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'))`
- **Indexes**:
  - `UNIQUE (order_number)`
  - `idx_orders_customer ON public.orders (customer_id, created_at DESC)`
  - `idx_orders_status ON public.orders (status, reservation_expires_at)`

---

#### 1.3.7 `order_items`
- **Purpose**: Order line items preserving immutable advertised listing snapshots for side-by-side misdescribed-item dispute review.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `order_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.orders(id) ON DELETE CASCADE` | |
| `product_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.products(id) ON DELETE RESTRICT` | Canonical original listing reference |
| `product_slug_snapshot` | `text` | `NOT NULL` | — | — | Purchase-time slug |
| `product_title_snapshot` | `text` | `NOT NULL` | — | — | Purchase-time title |
| `description_snapshot` | `text` | `NOT NULL` | — | — | Purchase-time description |
| `condition_grade_snapshot` | `text` | `NULL` | `NULL` | — | Purchase-time condition |
| `size_label_snapshot` | `text` | `NOT NULL` | — | — | Purchase-time size label |
| `garment_measurements_in_snapshot` | `jsonb` | `NOT NULL` | `'{}'::jsonb` | `CHECK (jsonb_typeof(garment_measurements_in_snapshot) = 'object')` | Purchase-time flat dimensions |
| `primary_image_path_snapshot` | `text` | `NULL` | `NULL` | — | Purchase-time primary photo path |
| `listed_unit_price_minor_snapshot` | `integer` | `NOT NULL` | — | `CHECK (listed_unit_price_minor_snapshot > 0)` | Purchase-time listed unit kobo |
| `quantity` | `integer` | `NOT NULL` | — | `CHECK (quantity > 0)` | |
| `listed_line_total_minor` | `integer` | `NOT NULL` | — | `CHECK (listed_line_total_minor = listed_unit_price_minor_snapshot * quantity)` | |

- **Unique Constraints & Indexes**:
  - `UNIQUE (order_id, product_id)`
  - `UNIQUE (id, order_id)` *(enables composite FK integrity from `thrift_return_requests`)*

---

#### 1.3.8 `inventory_reservations`
- **Purpose**: Strict 24-hour inventory holds linking orders to reserved units without decrementing `products.stock_quantity` prematurely.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `order_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.orders(id) ON DELETE CASCADE` | |
| `product_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.products(id) ON DELETE CASCADE` | |
| `is_one_of_one` | `boolean` | `NOT NULL` | — | — | Copied from `products.is_one_of_one` |
| `quantity` | `integer` | `NOT NULL` | — | `CHECK (quantity > 0)` | Must equal `1` when `is_one_of_one = true` |
| `status` | `text` | `NOT NULL` | `'held'` | `CHECK (status IN ('held', 'converted', 'released', 'expired'))` | Terminal states locked by trigger |
| `expires_at` | `timestamptz` | `NOT NULL` | — | `CHECK (expires_at = created_at + interval '24 hours')` | Immutable non-extendable deadline |
| `expired_at` | `timestamptz` | `NULL` | `NULL` | — | Populated when 24h expiry triggers |
| `expiry_notified_at` | `timestamptz` | `NULL` | `NULL` | — | Timestamp expiry notice queued/dispatched |
| `resolved_at` | `timestamptz` | `NULL` | `NULL` | — | Timestamp of conversion, release, or expiry |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |

- **Table-Level Constraints & Indexes**:
  - `UNIQUE (order_id, product_id)`
  - `CHECK (NOT is_one_of_one OR quantity = 1)`
  - `CHECK (status <> 'expired' OR (expired_at IS NOT NULL AND resolved_at IS NOT NULL))`
  - Partial unique index: `uq_one_active_hold_per_one_of_one ON public.inventory_reservations (product_id) WHERE status = 'held' AND is_one_of_one = true`
  - Covering index: `idx_reservations_product_held_active ON public.inventory_reservations (product_id, expires_at) INCLUDE (quantity) WHERE status = 'held'`
  - Partial index: `idx_reservations_held_expiry ON public.inventory_reservations (expires_at) WHERE status = 'held'`

---

#### 1.3.9 `order_access_tokens`
- **Purpose**: Stores SHA-256 hashes of 256-bit CSPRNG guest portal & agreement-review tokens with explicit revocation and expiry tracking.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `order_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.orders(id) ON DELETE CASCADE` | |
| `token_hash` | `text` | `NOT NULL` | — | `UNIQUE` | SHA-256 hex digest only |
| `scope` | `text` | `NOT NULL` | `'order_portal'` | `CHECK (scope IN ('order_portal', 'agreement_review'))` | |
| `expires_at` | `timestamptz` | `NOT NULL` | — | — | Portal tokens cover post-delivery 24h return window |
| `revoked_at` | `timestamptz` | `NULL` | `NULL` | — | Checked on every guest session request |
| `last_used_at` | `timestamptz` | `NULL` | `NULL` | — | |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |

- **Indexes**: `UNIQUE (token_hash)`, `idx_order_access_tokens_order ON public.order_access_tokens (order_id, scope)`

---

#### 1.3.10 `order_recovery_challenges`
- **Purpose**: Single-use, attempt-capped OTP challenges verifying ownership of the order's registered WhatsApp number for lost-link recovery (`/orders/recover`).

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `order_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.orders(id) ON DELETE CASCADE` | |
| `whatsapp_number_hash` | `text` | `NOT NULL` | — | — | SHA-256 of normalized E.164 WhatsApp number |
| `otp_hash` | `text` | `NOT NULL` | — | — | SHA-256 of single-use verification code |
| `attempt_count` | `integer` | `NOT NULL` | `0` | `CHECK (attempt_count >= 0 AND attempt_count <= 5)` | Locks after 5 failed attempts |
| `expires_at` | `timestamptz` | `NOT NULL` | — | — | 10-minute TTL |
| `consumed_at` | `timestamptz` | `NULL` | `NULL` | — | Atomic single-use replay guard |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |

- **Indexes**: `idx_order_recovery_order ON public.order_recovery_challenges (order_id, created_at DESC)`

---

#### 1.3.11 `custom_requests`
- **Purpose**: Mandatory-registration bespoke dressmaking and pattern drafting commissions, enforcing inches-only measurements and the 100% pre-production verified-payment gate.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `request_number` | `text` | `NOT NULL` | — | `UNIQUE` | Format `TE-CUS-YYYYMMDD-XXXX` |
| `customer_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.profiles(id) ON DELETE RESTRICT` | **Registration mandatory** |
| `saved_measurement_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.customer_measurements(id) ON DELETE SET NULL` | Optional template source |
| `notification_preference` | `text` | `NOT NULL` | — *(No SQL default)* | `CHECK (notification_preference IN ('whatsapp_only', 'email_only', 'both'))` | Active choice; validated against `profiles` |
| `service_type` | `text` | `NOT NULL` | — | `CHECK (service_type IN ('custom_dressmaking', 'pattern_drafting'))` | |
| `deliverable_type` | `text` | `NOT NULL` | — | `CHECK (deliverable_type IN ('physical_garment', 'digital_pattern', 'physical_pattern', 'digital_and_physical_pattern'))` | |
| `garment_type` | `text` | `NOT NULL` | — | — | |
| `style_notes` | `text` | `NOT NULL` | — | — | |
| `fabric_notes` | `text` | `NULL` | `NULL` | — | |
| `measurement_unit` | `text` | `NOT NULL` | `'in'` | `CHECK (measurement_unit = 'in')` | **Inches enforced** |
| `measurements_in` | `jsonb` | `NOT NULL` | — | `CHECK (jsonb_typeof(measurements_in) = 'object' AND measurements_in <> '{}'::jsonb)` *(recommended hardening)* | Immutable request-time inches snapshot; never sent in `wa.me` |
| `desired_date` | `date` | `NULL` | `NULL` | — | |
| `agreed_total_minor` | `integer` | `NULL` | `NULL` | `CHECK (agreed_total_minor IS NULL OR agreed_total_minor >= 0)` | Includes negotiated delivery fee |
| `amount_verified_minor` | `integer` | `NOT NULL` | `0` | `CHECK (amount_verified_minor >= 0)` | Sum of `payments` where `status = 'verified'` |
| `outstanding_balance_minor` | `integer` | `NOT NULL` | `0` | `CHECK (outstanding_balance_minor >= 0)` | `GREATEST(COALESCE(agreed_total_minor, 0) - amount_verified_minor, 0)` |
| `payment_verification_status` | `text` | `NOT NULL` | `'unpaid'` | `CHECK (payment_verification_status IN ('unpaid', 'partially_verified', 'fully_verified'))` | |
| `next_payment_deadline` | `date` | `NULL` | `NULL` | — | Next unpaid milestone deadline |
| `currency` | `text` | `NOT NULL` | `'NGN'` | `CHECK (currency = 'NGN')` | |
| `status` | `text` | `NOT NULL` | `'submitted'` | `CHECK (status IN ('submitted', 'negotiating', 'agreement_pending', 'agreement_confirmed', 'payment_pending', 'in_production', 'fitting_ready', 'ready_for_delivery', 'completed', 'declined', 'cancelled'))` | |
| `admin_notes` | `text` | `NULL` | `NULL` | — | Internal staff notes |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |
| `updated_at` | `timestamptz` | `NOT NULL` | `now()` | — | Maintained by `set_updated_at()` |

- **Table-Level Constraints**:
  - `CHECK (service_type <> 'custom_dressmaking' OR deliverable_type = 'physical_garment')`
  - `CHECK (service_type <> 'pattern_drafting' OR deliverable_type IN ('digital_pattern', 'physical_pattern', 'digital_and_physical_pattern'))`
  - `CHECK (status NOT IN ('in_production', 'fitting_ready', 'ready_for_delivery', 'completed') OR (agreed_total_minor IS NOT NULL AND amount_verified_minor >= agreed_total_minor AND outstanding_balance_minor = 0 AND payment_verification_status = 'fully_verified'))`
- **Indexes**:
  - `UNIQUE (request_number)`
  - `idx_custom_requests_customer ON public.custom_requests (customer_id, created_at DESC)`
  - `idx_custom_requests_status ON public.custom_requests (status, created_at DESC)`

---

#### 1.3.12 `custom_request_attachments`
- **Purpose**: Metadata linking private inspiration uploads (`custom-references` bucket) to a `custom_requests` record.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `custom_request_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.custom_requests(id) ON DELETE CASCADE` | |
| `storage_path` | `text` | `NOT NULL` | — | — | Private `custom-references` object key |
| `file_type` | `text` | `NOT NULL` | — | — | Validated image MIME |
| `file_size_bytes` | `integer` | `NOT NULL` | — | `CHECK (file_size_bytes > 0)` | |
| `uploaded_by` | `uuid` | `NOT NULL` | — | `REFERENCES public.profiles(id) ON DELETE RESTRICT` | |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |

- **Indexes**: `idx_custom_request_attachments_req ON public.custom_request_attachments (custom_request_id)`

---

#### 1.3.13 `agreements`
- **Purpose**: 1:0..1 parent agreement record tied exclusively to either an `order` or a `custom_request`, pointing to its active `current_version_id`.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `order_id` | `uuid` | `NULL` | `NULL` | `UNIQUE REFERENCES public.orders(id) ON DELETE CASCADE` | |
| `custom_request_id` | `uuid` | `NULL` | `NULL` | `UNIQUE REFERENCES public.custom_requests(id) ON DELETE CASCADE` | |
| `current_version_id` | `uuid` | `NULL` | `NULL` | `FOREIGN KEY (current_version_id) REFERENCES public.agreement_versions(id) DEFERRABLE INITIALLY DEFERRED` | Added via `ALTER TABLE` after `agreement_versions` |
| `status` | `text` | `NOT NULL` | `'pending_customer_confirmation'` | `CHECK (status IN ('pending_customer_confirmation', 'confirmed', 'declined', 'superseded', 'expired', 'cancelled'))` | |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |
| `updated_at` | `timestamptz` | `NOT NULL` | `now()` | — | Maintained by `set_updated_at()` |

- **Table-Level Constraints**:
  - `CHECK ((order_id IS NOT NULL AND custom_request_id IS NULL) OR (order_id IS NULL AND custom_request_id IS NOT NULL))`

---

#### 1.3.14 `agreement_versions`
- **Purpose**: Append-only immutable history of WhatsApp-negotiated terms, NGN pricing breakdowns, delivery fees, payment terms, and customer confirmation metadata.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `agreement_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.agreements(id) ON DELETE CASCADE` | |
| `version_number` | `integer` | `NOT NULL` | — | `CHECK (version_number >= 1)` | Sequential per agreement |
| `quote_kind` | `text` | `NOT NULL` | — | `CHECK (quote_kind IN ('original', 'revised', 'amendment'))` | |
| `base_price_minor` | `integer` | `NOT NULL` | — | `CHECK (base_price_minor >= 0)` | Negotiated base NGN kobo |
| `additional_charges_minor` | `integer` | `NOT NULL` | `0` | `CHECK (additional_charges_minor >= 0)` | Materials, rush, sizing extras |
| `amendment_fee_minor` | `integer` | `NOT NULL` | `0` | `CHECK (amendment_fee_minor >= 0)` | Post-quote scope amendment fee |
| `delivery_fee_minor` | `integer` | `NOT NULL` | `0` | `CHECK (delivery_fee_minor >= 0)` | Quoted delivery fee (`0` for pickup/digital) |
| `total_agreed_minor` | `integer` | `NOT NULL` | — | `CHECK (total_agreed_minor = base_price_minor + additional_charges_minor + amendment_fee_minor + delivery_fee_minor)` | Authoritative NGN total |
| `payment_arrangement` | `text` | `NOT NULL` | `'full_upfront'` | `CHECK (payment_arrangement IN ('full_upfront', 'deposit_and_balance', 'instalments'))` | Thrift orders restricted to `'full_upfront'` |
| `payment_deadline` | `date` | `NULL` | `NULL` | — | Final agreed balance deadline |
| `currency` | `text` | `NOT NULL` | `'NGN'` | `CHECK (currency = 'NGN')` | |
| `fulfilment_method` | `text` | `NOT NULL` | — | `CHECK (fulfilment_method IN ('delivery', 'pickup', 'digital_delivery', 'digital_and_physical'))` | |
| `expected_fulfilment_date` | `date` | `NOT NULL` | — | — | Agreed target date |
| `agreed_terms_summary` | `text` | `NOT NULL` | — | — | Human-readable terms summary |
| `revision_reason` | `text` | `NULL` | `NULL` | — | Required when `version_number > 1` |
| `charge_breakdown` | `jsonb` | `NOT NULL` | `'[]'::jsonb` | `CHECK (jsonb_typeof(charge_breakdown) = 'array')` | Itemized adjustments |
| `created_by_admin_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.profiles(id) ON DELETE RESTRICT` | Admin who recorded terms |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |
| `customer_decision` | `text` | `NOT NULL` | `'pending'` | `CHECK (customer_decision IN ('pending', 'confirmed', 'declined', 'superseded'))` | |
| `confirmed_by_customer_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.profiles(id) ON DELETE SET NULL` | Set for registered users |
| `confirmed_via` | `text` | `NULL` | `NULL` | `CHECK (confirmed_via IS NULL OR confirmed_via IN ('authenticated_portal', 'secure_guest_link'))` | |
| `customer_decided_at` | `timestamptz` | `NULL` | `NULL` | — | |
| `customer_decision_note` | `text` | `NULL` | `NULL` | — | |

- **Table-Level Constraints & Indexes**:
  - `UNIQUE (agreement_id, version_number)`
  - `CHECK (version_number = 1 OR revision_reason IS NOT NULL)`
  - `BEFORE UPDATE` immutability trigger locks all terms/pricing/creator fields and freezes the row permanently once `customer_decision <> 'pending'`.

---

#### 1.3.15 `payment_schedule_items`
- **Purpose**: Itemized payment milestones and deadlines bound to a specific `agreement_versions` row.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `agreement_version_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.agreement_versions(id) ON DELETE CASCADE` | |
| `installment_number` | `integer` | `NOT NULL` | — | `CHECK (installment_number >= 1)` | Sequential milestone order |
| `label` | `text` | `NOT NULL` | — | — | E.g., `"Deposit"`, `"Final Balance"` |
| `amount_minor` | `integer` | `NOT NULL` | — | `CHECK (amount_minor > 0)` | NGN kobo |
| `currency` | `text` | `NOT NULL` | `'NGN'` | `CHECK (currency = 'NGN')` | |
| `due_date` | `date` | `NOT NULL` | — | — | Milestone deadline |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |

- **Unique Constraints & Indexes**:
  - `UNIQUE (agreement_version_id, installment_number)`
  - `UNIQUE (id, agreement_version_id)` *(supports composite FK from `payments`)*
  - `idx_payment_schedule_version ON public.payment_schedule_items (agreement_version_id, due_date)`

---

#### 1.3.16 `payments`
- **Purpose**: Records customer payment claims/receipts and admin-verified NGN bank transfers or manual studio prepayments.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `order_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.orders(id) ON DELETE CASCADE` | Exclusive parent arc with `custom_request_id` |
| `custom_request_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.custom_requests(id) ON DELETE CASCADE` | |
| `agreement_version_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.agreement_versions(id) ON DELETE RESTRICT` | Bound to confirmed version |
| `payment_schedule_item_id` | `uuid` | `NULL` | `NULL` | Composite FK `(payment_schedule_item_id, agreement_version_id) REFERENCES public.payment_schedule_items(id, agreement_version_id)` | Prevents cross-version schedule spoofing |
| `payment_type` | `text` | `NOT NULL` | — | `CHECK (payment_type IN ('full', 'deposit', 'instalment', 'balance', 'amendment_extra'))` | Thrift requires `'full'` |
| `method` | `text` | `NOT NULL` | `'bank_transfer'` | `CHECK (method IN ('bank_transfer', 'manual_studio_prepayment'))` | Pay-on-pickup/delivery banned |
| `amount_minor` | `integer` | `NOT NULL` | — | `CHECK (amount_minor > 0)` | NGN kobo |
| `currency` | `text` | `NOT NULL` | `'NGN'` | `CHECK (currency = 'NGN')` | |
| `status` | `text` | `NOT NULL` | `'claimed'` | `CHECK (status IN ('claimed', 'proof_submitted', 'verified', 'rejected', 'refunded'))` | Claims never count as verified |
| `customer_claim_reference` | `text` | `NULL` | `NULL` | — | |
| `proof_storage_path` | `text` | `NULL` | `NULL` | — | Private `payment-proofs` path |
| `recorded_by_admin_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.profiles(id) ON DELETE SET NULL` | Populated when admin attaches WhatsApp receipt |
| `verified_by_admin_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.profiles(id) ON DELETE SET NULL` | Must have `role = 'admin'` |
| `verified_at` | `timestamptz` | `NULL` | `NULL` | — | |
| `verification_note` | `text` | `NULL` | `NULL` | — | |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |
| `updated_at` | `timestamptz` | `NOT NULL` | `now()` | — | Maintained by `set_updated_at()` |

- **Table-Level Constraints & Indexes**:
  - `CHECK ((order_id IS NOT NULL AND custom_request_id IS NULL) OR (order_id IS NULL AND custom_request_id IS NOT NULL))`
  - `CHECK (order_id IS NULL OR payment_type = 'full')`
  - `CHECK (status <> 'verified' OR (verified_by_admin_id IS NOT NULL AND verified_at IS NOT NULL))`
  - Indexes: `idx_payments_order ON public.payments (order_id, created_at DESC)`, `idx_payments_custom ON public.payments (custom_request_id, created_at DESC)`

---

#### 1.3.17 `deliveries`
- **Purpose**: Courier dispatch, studio pickup readiness, digital pattern delivery, and authoritative `delivered_at` / `collected_at` receipt timestamps.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `order_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.orders(id) ON DELETE CASCADE` | |
| `custom_request_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.custom_requests(id) ON DELETE CASCADE` | |
| `agreement_version_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.agreement_versions(id) ON DELETE RESTRICT` | |
| `fulfilment_method` | `text` | `NOT NULL` | — | `CHECK (fulfilment_method IN ('delivery', 'pickup', 'digital_delivery', 'digital_and_physical'))` | |
| `status` | `text` | `NOT NULL` | `'pending'` | `CHECK (status IN ('pending', 'preparing', 'ready_for_pickup', 'dispatched', 'digital_delivered', 'delivered', 'collected', 'failed'))` | |
| `courier_name` | `text` | `NULL` | `NULL` | — | |
| `tracking_reference` | `text` | `NULL` | `NULL` | — | |
| `digital_asset_storage_path` | `text` | `NULL` | `NULL` | — | Private `pattern-deliverables` path |
| `dispatched_at` | `timestamptz` | `NULL` | `NULL` | — | |
| `delivered_at` | `timestamptz` | `NULL` | `NULL` | — | Starts 24h return window |
| `collected_at` | `timestamptz` | `NULL` | `NULL` | — | Studio pickup collection timestamp (starts 24h window) |
| `updated_by_admin_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.profiles(id) ON DELETE SET NULL` | |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |
| `updated_at` | `timestamptz` | `NOT NULL` | `now()` | — | Maintained by `set_updated_at()` |

- **Table-Level Constraints & Indexes**:
  - `CHECK ((order_id IS NOT NULL AND custom_request_id IS NULL) OR (order_id IS NULL AND custom_request_id IS NOT NULL))`
  - `CHECK (status <> 'delivered' OR delivered_at IS NOT NULL)`
  - `CHECK (status <> 'collected' OR collected_at IS NOT NULL)`
  - Indexes: `idx_deliveries_order ON public.deliveries (order_id)`, `idx_deliveries_custom ON public.deliveries (custom_request_id)`

---

#### 1.3.18 `thrift_return_requests`
- **Purpose**: Item-level return, discretionary exchange, voluntary refund-exception, and misdescribed-item complaint records with 24h timing flags and owner-only resolutions.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `request_number` | `text` | `NOT NULL` | — | `UNIQUE` | Format `TE-RET-YYYYMMDD-XXXX` |
| `order_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.orders(id) ON DELETE RESTRICT` | |
| `order_item_id` | `uuid` | `NULL` | `NULL` | Composite FK `(order_item_id, order_id) REFERENCES public.order_items(id, order_id)` | Required `NOT NULL` for exchanges & misdescribed items |
| `original_product_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.products(id) ON DELETE RESTRICT` | Original catalog reference |
| `original_listing_snapshot` | `jsonb` | `NOT NULL` | `'{}'::jsonb` | `CHECK (jsonb_typeof(original_listing_snapshot) = 'object')` | Purchase-time listing snapshot for comparison |
| `customer_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.profiles(id) ON DELETE SET NULL` | |
| `customer_name` | `text` | `NOT NULL` | — | — | |
| `customer_whatsapp` | `text` | `NOT NULL` | — | `CHECK (customer_whatsapp ~ '^\+[1-9][0-9]{7,14}$')` | |
| `claim_category` | `text` | `NOT NULL` | — | `CHECK (claim_category IN ('change_of_mind', 'general_exchange', 'significantly_different_from_description'))` | Separates misdescribed claims |
| `request_type` | `text` | `NOT NULL` | — | `CHECK (request_type IN ('return', 'exchange', 'refund_exception', 'misdescribed_item'))` | |
| `requested_resolution` | `text` | `NULL` | `NULL` | `CHECK (requested_resolution IS NULL OR requested_resolution IN ('exchange', 'refund', 'owner_determination'))` | |
| `customer_reason` | `text` | `NOT NULL` | — | — | |
| `delivered_or_collected_at` | `timestamptz` | `NOT NULL` | — | — | Snapshot of `COALESCE(delivered_at, collected_at)` |
| `exchange_deadline_at` | `timestamptz` | `NOT NULL` | — | `CHECK (exchange_deadline_at = delivered_or_collected_at + interval '24 hours')` | |
| `submitted_within_24h` | `boolean` | `NOT NULL` | — | — | `created_at <= exchange_deadline_at` |
| `is_late_submission` | `boolean` | `NOT NULL` | `false` | `CHECK (is_late_submission = NOT submitted_within_24h)` | |
| `evidence_count` | `integer` | `NOT NULL` | `0` | `CHECK (evidence_count >= 0)` | Synced with `thrift_return_evidence` |
| `status` | `text` | `NOT NULL` | `'submitted'` | `CHECK (status IN ('submitted', 'under_review', 'approved_exchange', 'approved_refund_exception', 'approved_misdescribed_exchange', 'approved_misdescribed_refund', 'declined', 'completed_externally', 'cancelled'))` | Never auto-approved |
| `returned_item_condition_notes` | `text` | `NULL` | `NULL` | — | Inspection notes |
| `exchange_replacement_product_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.products(id) ON DELETE SET NULL` | |
| `decision_reason` | `text` | `NULL` | `NULL` | — | Mandatory on owner decision |
| `approved_amount_minor` | `integer` | `NULL` | `NULL` | `CHECK (approved_amount_minor IS NULL OR approved_amount_minor > 0)` | |
| `currency` | `text` | `NOT NULL` | `'NGN'` | `CHECK (currency = 'NGN')` | |
| `decided_by_admin_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.profiles(id) ON DELETE SET NULL` | |
| `decided_at` | `timestamptz` | `NULL` | `NULL` | — | |
| `completed_externally_at` | `timestamptz` | `NULL` | `NULL` | — | Off-website settlement timestamp |
| `external_handling_note` | `text` | `NULL` | `NULL` | — | |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |
| `updated_at` | `timestamptz` | `NOT NULL` | `now()` | — | Maintained by `set_updated_at()` |

- **Additional Table-Level Constraints & Indexes**:
  - `CHECK (claim_category NOT IN ('general_exchange', 'significantly_different_from_description') AND request_type NOT IN ('exchange', 'misdescribed_item') OR order_item_id IS NOT NULL)`
  - `CHECK (claim_category <> 'significantly_different_from_description' OR (request_type = 'misdescribed_item' AND order_item_id IS NOT NULL AND original_product_id IS NOT NULL))`
  - `CHECK ((request_type NOT IN ('exchange', 'misdescribed_item') AND claim_category <> 'significantly_different_from_description') OR evidence_count >= 1)`
  - `CHECK (status NOT IN ('approved_exchange', 'approved_refund_exception', 'approved_misdescribed_exchange', 'approved_misdescribed_refund', 'declined', 'completed_externally') OR (decided_by_admin_id IS NOT NULL AND decided_at IS NOT NULL AND decision_reason IS NOT NULL))`
  - `CHECK (status NOT IN ('approved_refund_exception', 'approved_misdescribed_refund') OR approved_amount_minor IS NOT NULL)`
  - `CHECK (status NOT IN ('submitted', 'under_review', 'approved_exchange', 'approved_misdescribed_exchange', 'declined', 'cancelled') OR approved_amount_minor IS NULL)`
  - Indexes: `UNIQUE (request_number)`, `idx_thrift_returns_order ON public.thrift_return_requests (order_id, created_at DESC)`, `idx_thrift_returns_status ON public.thrift_return_requests (claim_category, status, is_late_submission, created_at DESC)`

---

#### 1.3.19 `thrift_return_evidence`
- **Purpose**: Mandatory photographic evidence stored in private `return-evidence`, bound to both return request and order.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `return_request_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.thrift_return_requests(id) ON DELETE CASCADE` | |
| `order_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.orders(id) ON DELETE RESTRICT` | |
| `storage_path` | `text` | `NOT NULL` | — | `UNIQUE` | Inside private `return-evidence` bucket |
| `mime_type` | `text` | `NOT NULL` | — | `CHECK (mime_type IN ('image/jpeg', 'image/png', 'image/webp'))` | |
| `file_size_bytes` | `integer` | `NOT NULL` | — | `CHECK (file_size_bytes > 0)` | |
| `uploaded_by_profile_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.profiles(id) ON DELETE SET NULL` | |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |

- **Indexes**: `UNIQUE (storage_path)`, `idx_return_evidence_request ON public.thrift_return_evidence (return_request_id)`, `idx_return_evidence_order ON public.thrift_return_evidence (order_id)`

---

#### 1.3.20 `communication_logs`
- **Purpose**: Append-only operational communication timeline (WhatsApp handoffs, portal actions, expiry notifications, internal staff notes).

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `order_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.orders(id) ON DELETE CASCADE` | Exclusive parent arc |
| `custom_request_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.custom_requests(id) ON DELETE CASCADE` | |
| `channel` | `text` | `NOT NULL` | — | `CHECK (channel IN ('whatsapp', 'website_portal', 'internal_note'))` | `internal_note` hidden from customers |
| `event_type` | `text` | `NOT NULL` | — | — | E.g., `whatsapp_link_opened`, `reservation_expired` |
| `summary` | `text` | `NOT NULL` | — | — | |
| `actor_profile_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.profiles(id) ON DELETE SET NULL` | |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |

- **Constraints & Indexes**:
  - `CHECK ((order_id IS NOT NULL AND custom_request_id IS NULL) OR (order_id IS NULL AND custom_request_id IS NOT NULL))`
  - Indexes: `idx_comm_logs_order ON public.communication_logs (order_id, created_at DESC)`, `idx_comm_logs_custom ON public.communication_logs (custom_request_id, created_at DESC)`

---

#### 1.3.21 `notification_logs`
- **Purpose**: Automated outbound notification attempt ledger recording provider dispatch outcomes without asserting delivery.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `order_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.orders(id) ON DELETE CASCADE` | |
| `custom_request_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.custom_requests(id) ON DELETE CASCADE` | |
| `profile_id` | `uuid` | `NULL` | `NULL` | `REFERENCES public.profiles(id) ON DELETE SET NULL` | |
| `channel` | `text` | `NOT NULL` | — | `CHECK (channel IN ('whatsapp', 'email'))` | |
| `event_type` | `text` | `NOT NULL` | — | — | |
| `attempt_status` | `text` | `NOT NULL` | — | `CHECK (attempt_status IN ('queued', 'sent_to_provider', 'failed', 'skipped_no_provider'))` | |
| `provider_name` | `text` | `NULL` | `NULL` | — | Populated only once provider is selected |
| `provider_message_id` | `text` | `NULL` | `NULL` | — | |
| `error_message` | `text` | `NULL` | `NULL` | — | |
| `attempted_at` | `timestamptz` | `NOT NULL` | `now()` | — | |

- **Constraints & Indexes**:
  - Recommended hardening: `CHECK (num_nonnulls(order_id, custom_request_id) <= 1 AND num_nonnulls(order_id, custom_request_id, profile_id) >= 1)`
  - Indexes: `idx_notification_logs_order ON public.notification_logs (order_id, attempted_at DESC)`, `idx_notification_logs_custom ON public.notification_logs (custom_request_id, attempted_at DESC)`, `idx_notification_logs_profile ON public.notification_logs (profile_id, attempted_at DESC)`

---

#### 1.3.22 `admin_audit_logs`
- **Purpose**: Append-only immutable administrative audit trail covering bootstrap, role changes, payment verification, return decisions, and post-return stock inspection.

| Column | PostgreSQL Type | Nullable | Default | Constraints & Keys | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `id` | `uuid` | `NOT NULL` | `gen_random_uuid()` | `PRIMARY KEY` | |
| `actor_id` | `uuid` | `NOT NULL` | — | `REFERENCES public.profiles(id) ON DELETE RESTRICT` | Prevents deleting audited admin records |
| `action` | `text` | `NOT NULL` | — | — | E.g., `admin.bootstrapped`, `payment.verified` |
| `entity_type` | `text` | `NOT NULL` | — | — | |
| `entity_id` | `uuid` | `NOT NULL` | — | — | |
| `changes` | `jsonb` | `NOT NULL` | `'{}'::jsonb` | `CHECK (jsonb_typeof(changes) = 'object')` | |
| `created_at` | `timestamptz` | `NOT NULL` | `now()` | — | |

- **Indexes**: `idx_admin_audit_entity ON public.admin_audit_logs (entity_type, entity_id, created_at DESC)`, `idx_admin_audit_actor ON public.admin_audit_logs (actor_id, created_at DESC)`

---

### 1.4 Critical Proposed Table & Constraint SQL Examples

```sql
-- PROPOSED SQL — NOT EXECUTED
-- Illustrates composite FK, non-extendable 24h checks, and concurrency indexes.

CREATE UNIQUE INDEX uq_one_active_hold_per_one_of_one
  ON public.inventory_reservations (product_id)
  WHERE status = 'held' AND is_one_of_one = true;

CREATE INDEX idx_reservations_product_held_active
  ON public.inventory_reservations (product_id, expires_at)
  INCLUDE (quantity)
  WHERE status = 'held';

CREATE INDEX idx_reservations_held_expiry
  ON public.inventory_reservations (expires_at)
  WHERE status = 'held';

-- Composite FK preventing cross-order item spoofing on returns/complaints
ALTER TABLE public.thrift_return_requests
  ADD CONSTRAINT fk_returns_same_order_item
  FOREIGN KEY (order_item_id, order_id)
  REFERENCES public.order_items (id, order_id);

-- Composite FK preventing cross-version schedule spoofing on payments
ALTER TABLE public.payments
  ADD CONSTRAINT fk_payments_schedule_item_version
  FOREIGN KEY (payment_schedule_item_id, agreement_version_id)
  REFERENCES public.payment_schedule_items (id, agreement_version_id);

-- Deferred circular FK between agreements and agreement_versions
ALTER TABLE public.agreements
  ADD CONSTRAINT fk_agreements_current_version
  FOREIGN KEY (current_version_id)
  REFERENCES public.agreement_versions (id)
  DEFERRABLE INITIALLY DEFERRED;
```

---

## 2. Complete Row-Level Security (RLS) Policies

### 2.1 Security Boundaries & Helper Architecture
- **Mandatory Enforcement**: `ALTER TABLE public.<table_name> ENABLE ROW LEVEL SECURITY;` is required in the same migration file as every `CREATE TABLE`.
- **Guest Access Isolation**: `anon` sessions **never** receive direct PostgreSQL RLS read access to `orders`, `order_items`, `agreements`, `payments`, `deliveries`, `thrift_return_requests`, `order_access_tokens`, or `order_recovery_challenges`. All guest reads/writes flow through validated Next.js API routes using `SUPABASE_SECRET_KEY` (`service_role`, `import "server-only"`) **after** verifying both the HMAC-SHA256 `HttpOnly` cookie and `order_access_tokens` (`revoked_at IS NULL AND expires_at > now()`).
- **Admin Role Lookup (`public.is_admin()`)**: Uses `SECURITY DEFINER` + `STABLE` + `SET search_path = pg_catalog, public` so RLS checks on `profiles` and child tables evaluate cleanly without infinite RLS recursion.
- **No Unconstrained Customer `UPDATE` on Workflow Tables**: Although `docs/security-and-rls.md` mentions allowing customers to update `notification_preference` on `orders` and `custom_requests` via validated server routes, direct browser `UPDATE` RLS policies for `authenticated` customers on `orders`, `custom_requests`, `agreements`, or `agreement_versions` must **not** grant broad row updates; instead, either route `notification_preference` updates through a dedicated server route (`service_role`) or a narrow `SECURITY DEFINER` RPC (`update_notification_preference`) so client calls using `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` can never mutate workflow status, totals, or measurements.

### 2.2 Complete Table-by-Table Permission Matrix

*(Note: `service_role` bypasses RLS automatically in Supabase PostgreSQL and is invoked strictly inside server-only modules.)*

| Table | `SELECT` | `INSERT` | `UPDATE` | `DELETE` |
| :--- | :--- | :--- | :--- | :--- |
| **`profiles`** | `authenticated`: `id = auth.uid() OR public.is_admin()` | `authenticated`: `id = auth.uid() AND role = 'customer'` *(signup handled by `handle_new_user`)* | `authenticated`: `(id = auth.uid() AND role = (SELECT p.role FROM public.profiles p WHERE p.id = auth.uid())) OR public.is_admin()` | Denied to `anon` / `authenticated` (`service_role` only) |
| **`customer_measurements`** | `authenticated`: `customer_id = auth.uid() OR public.is_admin()` | `authenticated`: `customer_id = auth.uid()` | `authenticated`: `customer_id = auth.uid()` | `authenticated`: `customer_id = auth.uid()` |
| **`categories`** | `anon` & `authenticated`: `is_active = true OR public.is_admin()` | `authenticated`: `public.is_admin()` | `authenticated`: `public.is_admin()` | `authenticated`: `public.is_admin()` |
| **`products`** | `anon` & `authenticated`: `status IN ('active', 'reserved') OR public.is_admin()` | `authenticated`: `public.is_admin()` | `authenticated`: `public.is_admin()` | `authenticated`: `public.is_admin()` |
| **`product_images`** | `anon` & `authenticated`: `EXISTS (SELECT 1 FROM public.products p WHERE p.id = product_id AND (p.status IN ('active', 'reserved') OR public.is_admin()))` | `authenticated`: `public.is_admin()` | `authenticated`: `public.is_admin()` | `authenticated`: `public.is_admin()` |
| **`orders`** | `authenticated`: `customer_id = auth.uid() OR public.is_admin()` *(guest via `service_role` server session)* | Denied to `anon` / `authenticated` (`create_order_with_reservation` via `service_role`) | `authenticated`: `public.is_admin()` *(customer `notification_preference` via validated server route)* | Denied |
| **`order_items`** | `authenticated`: `EXISTS (SELECT 1 FROM public.orders o WHERE o.id = order_id AND (o.customer_id = auth.uid() OR public.is_admin()))` | Denied to `anon` / `authenticated` (`create_order_with_reservation`) | Denied | Denied |
| **`inventory_reservations`** | `authenticated`: `public.is_admin()` | Denied (`create_order_with_reservation`) | Denied to direct browser (`release_expired_reservations`, `verify_payment`, or `public.is_admin()` RPC) | Denied |
| **`order_access_tokens`** | **Denied to all browser clients** (`service_role` only) | Denied (`service_role` only) | Denied (`service_role` only) | Denied |
| **`order_recovery_challenges`** | **Denied to all browser clients** (`service_role` only) | Denied (`service_role` only) | Denied (`service_role` only) | Denied |
| **`custom_requests`** | `authenticated`: `customer_id = auth.uid() OR public.is_admin()` | `authenticated`: `customer_id = auth.uid()` *(prefer routing via `create_custom_request` RPC)* | `authenticated`: `public.is_admin()` *(customer `notification_preference` via validated server route)* | Denied |
| **`custom_request_attachments`** | `authenticated`: `EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = custom_request_id AND (cr.customer_id = auth.uid() OR public.is_admin()))` | `authenticated`: `uploaded_by = auth.uid() AND EXISTS (... cr.customer_id = auth.uid())` *(via server route)* | Denied | `authenticated`: `public.is_admin()` |
| **`agreements`** | `authenticated`: parent `order` or `custom_request` owned by `auth.uid()` OR `public.is_admin()` | `authenticated`: `public.is_admin()` | `authenticated`: `public.is_admin()` *(customer decisions via `confirm_agreement_version` RPC)* | Denied |
| **`agreement_versions`** | `authenticated`: parent `agreements` visible to `auth.uid()` OR `public.is_admin()` | `authenticated`: `public.is_admin() AND created_by_admin_id = auth.uid()` | Denied to direct table updates (`confirm_agreement_version` RPC only; financial terms frozen) | Denied |
| **`payment_schedule_items`** | `authenticated`: parent `agreement_versions` visible to `auth.uid()` OR `public.is_admin()` | `authenticated`: `public.is_admin()` | Denied (immutable) | Denied |
| **`payments`** | `authenticated`: parent `order` or `custom_request` owned by `auth.uid()` OR `public.is_admin()` | `authenticated`: `((parent owned by auth.uid() AND status IN ('claimed', 'proof_submitted') AND verified_by_admin_id IS NULL AND verified_at IS NULL AND recorded_by_admin_id IS NULL) OR public.is_admin())` *(recommended: enforce server route `/api/payments/claim`)* | **`authenticated`: `public.is_admin()` ONLY** | Denied |
| **`deliveries`** | `authenticated`: parent `order` or `custom_request` owned by `auth.uid()` OR `public.is_admin()` | `authenticated`: `public.is_admin()` | `authenticated`: `public.is_admin()` | Denied |
| **`thrift_return_requests`** | `authenticated`: `EXISTS (SELECT 1 FROM public.orders o WHERE o.id = order_id AND (o.customer_id = auth.uid() OR public.is_admin()))` *(guest via server session)* | Denied to direct table inserts (`submit_thrift_return_request` RPC only) | **`authenticated`: `public.is_admin()` ONLY** (`decide_thrift_return_request`) | Denied |
| **`thrift_return_evidence`** | `authenticated`: `EXISTS (SELECT 1 FROM public.orders o WHERE o.id = order_id AND (o.customer_id = auth.uid() OR public.is_admin()))` *(guest via server session)* | Denied to direct table inserts (`submit_thrift_return_request` RPC only) | Denied (immutable evidence) | `authenticated`: `public.is_admin()` |
| **`communication_logs`** | `authenticated`: `public.is_admin() OR (channel <> 'internal_note' AND parent owned by auth.uid())` | `authenticated`: `public.is_admin()` *(server events via `service_role`)* | Denied (append-only) | Denied |
| **`notification_logs`** | `authenticated`: `public.is_admin() OR profile_id = auth.uid() OR parent owned by auth.uid()` | Denied (`service_role` / Cron logger only) | Denied (`service_role` / Cron logger only) | Denied |
| **`admin_audit_logs`** | `authenticated`: `public.is_admin()` | Denied (`service_role` / `SECURITY DEFINER` RPC/triggers only) | Denied (append-only) | Denied |

### 2.3 Proposed Critical RLS Policy SQL Examples

```sql
-- PROPOSED SQL — NOT EXECUTED

-- 1. Enable RLS across all tables
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.order_access_tokens ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.order_recovery_challenges ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;

-- 2. profiles: self-read/update (role locked) + admin visibility
CREATE POLICY profiles_select_self_or_admin
  ON public.profiles FOR SELECT
  TO authenticated
  USING (id = auth.uid() OR public.is_admin());

CREATE POLICY profiles_insert_self_customer
  ON public.profiles FOR INSERT
  TO authenticated
  WITH CHECK (id = auth.uid() AND role = 'customer');

CREATE POLICY profiles_update_self_role_locked
  ON public.profiles FOR UPDATE
  TO authenticated
  USING (id = auth.uid() OR public.is_admin())
  WITH CHECK (
    public.is_admin()
    OR (
      id = auth.uid()
      AND role = (SELECT p.role FROM public.profiles p WHERE p.id = auth.uid())
    )
  );

-- 3. orders & order_access_tokens / order_recovery_challenges
CREATE POLICY orders_select_owner_or_admin
  ON public.orders FOR SELECT
  TO authenticated
  USING (customer_id = auth.uid() OR public.is_admin());

CREATE POLICY orders_update_admin_only
  ON public.orders FOR UPDATE
  TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());

-- Zero policies on order_access_tokens & order_recovery_challenges:
-- RLS enabled + zero policies = default DENY for all anon & authenticated callers.

-- 4. payments: claims cannot self-verify; only admin updates
CREATE POLICY payments_select_owner_or_admin
  ON public.payments FOR SELECT
  TO authenticated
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

CREATE POLICY payments_update_admin_only
  ON public.payments FOR UPDATE
  TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());
```

---

## 3. Storage Security & Bucket Policies

### 3.1 Bucket Inventory & Access Model (5 Buckets)

| Bucket ID | Visibility | File Size Limit | Allowed MIME Types | Canonical Object Path Convention | Client Access Model |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`product-media`** | **Public** | `5242880` (5 MB) | `image/jpeg`, `image/png`, `image/webp` | `products/<product_id>/<uuid>.<ext>` | Public `SELECT` on `storage.objects`; `INSERT`/`UPDATE`/`DELETE` `public.is_admin()` only |
| **`custom-references`** | **Private** | `5242880` (5 MB) | `image/jpeg`, `image/png`, `image/webp` | `custom-requests/<customer_id>/<custom_request_id>/<uuid>.<ext>` | **Zero direct `anon`/`authenticated` Storage RLS**. Read/Upload solely via 5–15 min signed URLs from `POST /api/uploads/sign` (owner or `is_admin()`) |
| **`payment-proofs`** | **Private** | `5242880` (5 MB) | `image/jpeg`, `image/png`, `image/webp`, `application/pdf` | `orders/<order_id>/payments/<uuid>.<ext>` or `custom-requests/<custom_request_id>/payments/<uuid>.<ext>` | **Zero direct `anon`/`authenticated` Storage RLS**. Signed URLs via `POST /api/uploads/sign` for verified owner/guest session or `is_admin()` |
| **`return-evidence`** | **Private** | `5242880` (5 MB) | `image/jpeg`, `image/png`, `image/webp` | `orders/<order_id>/returns/<uuid>.<ext>` | **Zero direct `anon`/`authenticated` Storage RLS**. Signed URLs via `POST /api/uploads/sign` for verified order owner/guest session or `is_admin()`; `DELETE` admin/server only |
| **`pattern-deliverables`** | **Private** | `26214400` (25 MB) *(or 5–25 MB; confirm exact cap)* | `application/pdf`, `image/png`, `image/jpeg`, `application/zip` | `custom-requests/<customer_id>/<custom_request_id>/deliverables/<uuid>.<ext>` | **Zero direct `anon`/`authenticated` Storage RLS**. Admin upload (`service_role`); signed read URL issued only to `is_admin()` or verified owner after 100% payment verification & delivery |

### 3.2 Why Direct Client RLS Is Disabled on the 4 Private Buckets
1. Guest thrift orders have `auth.uid() IS NULL`, making path-based `auth.uid()` Storage RLS impossible without opening `anon` bucket access.
2. Keeping all 4 private buckets closed to `anon` and `authenticated` in `storage.objects` eliminates path-guessing and broken guest/auth RLS edge cases.
3. Every signed upload/read goes through `POST /api/uploads/sign` (`import "server-only"`), which validates session identity (Auth UID or HMAC guest cookie + active `order_access_tokens`), parent record ownership, MIME allowlist, file size, and custom payment/delivery state before calling `supabaseAdmin.storage.from(bucket).createSignedUploadUrl(...)` / `createSignedUrl(..., ttl)`.

### 3.3 Proposed Storage Bucket & Object Policy SQL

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

-- Public read / admin write ONLY for product-media.
-- Private buckets intentionally have NO anon or authenticated storage.objects policies.
CREATE POLICY product_media_public_read
  ON storage.objects FOR SELECT
  TO public
  USING (bucket_id = 'product-media');

CREATE POLICY product_media_admin_write
  ON storage.objects FOR INSERT
  TO authenticated
  WITH CHECK (bucket_id = 'product-media' AND public.is_admin());

CREATE POLICY product_media_admin_update
  ON storage.objects FOR UPDATE
  TO authenticated
  USING (bucket_id = 'product-media' AND public.is_admin())
  WITH CHECK (bucket_id = 'product-media' AND public.is_admin());

CREATE POLICY product_media_admin_delete
  ON storage.objects FOR DELETE
  TO authenticated
  USING (bucket_id = 'product-media' AND public.is_admin());
```

---

## 4. Database Functions, Triggers & Atomic RPCs

### 4.1 Trigger Functions Inventory

| Function Name | Table & Timing | Security / Search Path | Business Rule & Integrity Enforcement |
| :--- | :--- | :--- | :--- |
| `public.set_updated_at()` | `BEFORE UPDATE` on tables with `updated_at` | `INVOKER` | Stamps `NEW.updated_at = now()` |
| `public.handle_new_user()` | `AFTER INSERT ON auth.users` | `SECURITY DEFINER`, `SET search_path = pg_catalog, public` | Creates `profiles` row forcing `role = 'customer'`, extracting `full_name` safely (`COALESCE(NULLIF(trim(raw_user_meta_data->>'full_name'), ''), split_part(email, '@', 1), 'Customer')`) and mirroring `email` |
| `public.prevent_role_escalation()` | `BEFORE UPDATE ON public.profiles` | `SECURITY DEFINER`, `SET search_path = pg_catalog, public` | Blocks changing `profiles.role` unless `auth.role() = 'service_role'` OR `public.is_admin()` |
| `public.validate_profile_contact_guard()` | `BEFORE UPDATE OF email, whatsapp_number, notification_preference ON public.profiles` | `INVOKER` | Enforces required channels for `profiles.notification_preference` and **blocks clearing `email` or `whatsapp_number` to `NULL`** while any non-terminal `custom_requests` (`status NOT IN ('completed', 'declined', 'cancelled')`) depends on that channel |
| `public.validate_custom_request_notification_contact()` | `BEFORE INSERT OR UPDATE OF notification_preference, customer_id ON public.custom_requests` | `INVOKER` | Locks/reads `profiles` and rejects insert/update unless `whatsapp_only` has valid E.164 `whatsapp_number`, `email_only` has valid `email`, or `both` has both |
| `public.lock_inventory_reservation_lifecycle()` | `BEFORE UPDATE ON public.inventory_reservations` | `INVOKER` | Blocks altering `expires_at`, `created_at`, `is_one_of_one`, or `quantity`; blocks transitioning terminal `'expired'`, `'released'`, or `'converted'` back to `'held'` |
| `public.enforce_agreement_version_immutability()` | `BEFORE UPDATE OR DELETE ON public.agreement_versions` | `INVOKER` | Blocks `DELETE`; blocks modifying pricing, `payment_arrangement`, `payment_deadline`, `fulfilment_method`, `expected_fulfilment_date`, `agreed_terms_summary`, `revision_reason`, `charge_breakdown`, `created_by_admin_id`, or `created_at`; freezes entire row once `OLD.customer_decision <> 'pending'` |
| `public.enforce_payment_schedule_immutability()` | `BEFORE UPDATE OR DELETE ON public.payment_schedule_items` | `INVOKER` | Blocks all updates and deletes once inserted (unless parent `agreement_versions` is deleted via cascade only in dev rollback) |
| `public.validate_payment_integrity()` | `BEFORE INSERT OR UPDATE ON public.payments` | `INVOKER` | Ensures `agreement_version_id` belongs to the same parent `order_id` or `custom_request_id`; for thrift orders enforces `amount_minor = agreed_total_minor` and rejects claims/verifications if hold `expires_at <= now()` or order is `'expired'`/`'cancelled'`; verifies `verified_by_admin_id` has `role = 'admin'` |
| `public.validate_delivery_payment_gate()` | `BEFORE INSERT OR UPDATE ON public.deliveries` | `INVOKER` | On thrift orders, blocks `'ready_for_pickup'`, `'dispatched'`, `'delivered'`, and `'collected'` unless parent order is `payment_verified` / has verified full payment; on custom requests, blocks `'in_fulfilment'`/`'dispatched'`/`'digital_delivered'`/`'delivered'`/`'collected'` unless `payment_verification_status = 'fully_verified'` |
| `public.sync_thrift_return_evidence_count()` | `AFTER INSERT OR DELETE ON public.thrift_return_evidence` | `SECURITY DEFINER`, `SET search_path = pg_catalog, public` | Keeps `thrift_return_requests.evidence_count` synchronized with attached evidence rows |

### 4.2 Atomic RPC Functions & Privilege Matrix

> **Critical PostgREST Rule**: PostgreSQL grants `EXECUTE` on newly created functions in `public` to `PUBLIC` (inheriting to `anon` and `authenticated`) by default. **Every `SECURITY DEFINER` function below must explicitly run `REVOKE ALL ON FUNCTION ... FROM PUBLIC, anon, authenticated;` and grant execute strictly to its intended caller.**

| Function Name | Privilege Grant | Concurrency / Locking | Responsibilities |
| :--- | :--- | :--- | :--- |
| `public.is_admin()` | `GRANT EXECUTE TO authenticated, service_role` *(revoked from `PUBLIC`, `anon`)* | `STABLE` | Checks `EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin')` |
| `public.bootstrap_initial_admin()` | **`service_role` ONLY** | `pg_advisory_xact_lock` | Verifies confirmed `seyontovisode2@gmail.com` in `auth.users`, verifies zero existing admins, sets `profiles.role = 'admin'`, writes `admin.bootstrapped` to `admin_audit_logs`; self-locks permanently |
| `public.grant_admin_role(target_profile_id, reason)` | `authenticated` (gated internally by `public.is_admin()`) + `service_role` | `FOR UPDATE` on target profile | Existing admin promotes staff account and writes `admin.role_granted` audit log |
| `public.create_order_with_reservation(...)` | **`service_role` ONLY** (invoked via `POST /api/orders`) | Sorts items by `product_id`, locks `products` `FOR UPDATE` | Sweeps/excludes overdue holds (`expires_at <= now()`), computes `remaining_stock = stock_quantity - SUM(active unexpired held)`, rejects `qty > remaining_stock` (`409`), inserts `orders` + `order_items` snapshots + `inventory_reservations` (without decrementing `stock_quantity`; marks one-of-one `products.status = 'reserved'`) + hashed `order_access_tokens` |
| `public.create_custom_request(...)` | `authenticated` + `service_role` | `FOR UPDATE` on caller's `profiles` row | Persists optional contact updates to `profiles`, validates active `notification_preference` + inches (`'in'`), inserts `custom_requests` + `custom_request_attachments` |
| `public.update_product_stock(...)` | `authenticated` (`public.is_admin()`) + `service_role` | `FOR UPDATE` on `products` | Aggregates active unexpired `'held'` qty; rejects lowering `stock_quantity < committed_held_qty`; updates `status` & writes `admin_audit_logs` |
| `public.record_agreement_version(...)` | `authenticated` (`public.is_admin()`) + `service_role` | `FOR UPDATE` on parent `order`/`custom_request` & `agreements` | Rejects expired/cancelled thrift orders; enforces `payment_arrangement = 'full_upfront'` for thrift; validates schedule item sum = `total_agreed_minor`; marks prior `'pending'` version `'superseded'`; inserts `v+1` + schedule items; updates `agreements.current_version_id`; writes communication + audit logs |
| `public.confirm_agreement_version(...)` | **`service_role` ONLY** (invoked by `/api/agreements/[id]/confirm` after checking auth OR guest HMAC cookie + `order_access_tokens`) | `FOR UPDATE` on parent + `agreements` + `agreement_versions` | Rejects expired holds; freezes version as `'confirmed'` or `'declined'`; sets `orders.agreed_total_minor` & `status = 'agreement_confirmed'` OR recalculates `custom_requests` `outstanding_balance_minor` & `payment_verification_status` (reverting `'in_production'` → `'payment_pending'` if balance > 0) |
| `public.verify_payment(...)` | `authenticated` (`public.is_admin()`) + `service_role` | Locks `products` (`FOR UPDATE`) **before** `inventory_reservations` & `orders`/`custom_requests` | Thrift: rejects `expires_at <= now()`, enforces 100% full `agreed_total_minor`, marks hold `'converted'`, decrements `products.stock_quantity`, shifts `status = 'sold'` when `0`. Custom: recomputes `amount_verified_minor` & `outstanding_balance_minor`, unlocks `'fully_verified'` at `0` balance. Logs `admin_audit_logs` |
| `public.release_expired_reservations()` | **`service_role` ONLY** (invoked by Vercel Cron) | Locks expired holds + parent `products` (`FOR UPDATE` in `product_id` order) | Marks expired `'held'` rows (`expires_at <= now()`) → `'expired'` across `pending_whatsapp`..`payment_pending`, marks `orders` & pending `agreements` `'expired'`, restores one-of-one `products.status = 'active'` without touching `stock_quantity`, logs `communication_logs` + queues `notification_logs` |
| `public.submit_thrift_return_request(...)` | **`service_role` ONLY** (invoked by `POST /api/returns`) | `FOR UPDATE` on `orders` | Validates ownership, same-order `order_item_id`, `COALESCE(delivered_at, collected_at)`, 24h deadline/`is_late_submission`, `>= 1` evidence photo for exchanges/misdescribed items, binds `original_product_id` + `original_listing_snapshot`, inserts request + evidence in one transaction |
| `public.decide_thrift_return_request(...)` | `authenticated` (`public.is_admin()`) + `service_role` | `FOR UPDATE` on `thrift_return_requests` | Records owner decision, `decision_reason`, optional `approved_amount_minor` (for refund outcomes only), `returned_item_condition_notes`, `decided_by_admin_id`, `decided_at`, and `admin_audit_logs`; **never auto-reactivates returned thrift `products`** |

### 4.3 Critical Proposed SQL Examples (Functions & Triggers)

```sql
-- PROPOSED SQL — NOT EXECUTED

-- A. Safe Signup Profile Trigger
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
    NULLIF(btrim(NEW.raw_user_meta_data ->> 'full_name'), ''),
    NULLIF(split_part(COALESCE(NEW.email, ''), '@', 1), ''),
    'Customer'
  );

  INSERT INTO public.profiles (id, full_name, email, role)
  VALUES (NEW.id, v_full_name, NEW.email, 'customer')
  ON CONFLICT (id) DO NOTHING;

  RETURN NEW;
END;
$$;

-- B. Protected First-Admin Bootstrap (service_role only)
CREATE OR REPLACE FUNCTION public.bootstrap_initial_admin()
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth
AS $$
DECLARE
  v_target_id uuid;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('tianah_empire_bootstrap_initial_admin'));

  IF EXISTS (SELECT 1 FROM public.profiles WHERE role = 'admin') THEN
    RAISE EXCEPTION 'Initial administrator already exists.' USING ERRCODE = '42501';
  END IF;

  SELECT u.id INTO v_target_id
  FROM auth.users u
  JOIN public.profiles p ON p.id = u.id
  WHERE lower(u.email) = 'seyontovisode2@gmail.com'
    AND u.email_confirmed_at IS NOT NULL
  LIMIT 1;

  IF v_target_id IS NULL THEN
    RAISE EXCEPTION 'Verified initial admin account not found or email unconfirmed.'
      USING ERRCODE = 'P0002';
  END IF;

  UPDATE public.profiles
  SET role = 'admin', updated_at = now()
  WHERE id = v_target_id;

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (
    v_target_id,
    'admin.bootstrapped',
    'profiles',
    v_target_id,
    jsonb_build_object('role', 'admin', 'email', 'seyontovisode2@gmail.com')
  );

  RETURN v_target_id;
END;
$$;

REVOKE ALL ON FUNCTION public.bootstrap_initial_admin() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bootstrap_initial_admin() TO service_role;

-- C. Agreement Version Immutability Trigger
CREATE OR REPLACE FUNCTION public.enforce_agreement_version_immutability()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'agreement_versions rows are append-only and cannot be deleted.';
  END IF;

  IF OLD.customer_decision <> 'pending' THEN
    RAISE EXCEPTION 'Confirmed, declined, or superseded agreement versions are frozen.';
  END IF;

  IF NEW.agreement_id IS DISTINCT FROM OLD.agreement_id
     OR NEW.version_number IS DISTINCT FROM OLD.version_number
     OR NEW.quote_kind IS DISTINCT FROM OLD.quote_kind
     OR NEW.base_price_minor IS DISTINCT FROM OLD.base_price_minor
     OR NEW.additional_charges_minor IS DISTINCT FROM OLD.additional_charges_minor
     OR NEW.amendment_fee_minor IS DISTINCT FROM OLD.amendment_fee_minor
     OR NEW.delivery_fee_minor IS DISTINCT FROM OLD.delivery_fee_minor
     OR NEW.total_agreed_minor IS DISTINCT FROM OLD.total_agreed_minor
     OR NEW.payment_arrangement IS DISTINCT FROM OLD.payment_arrangement
     OR NEW.payment_deadline IS DISTINCT FROM OLD.payment_deadline
     OR NEW.currency IS DISTINCT FROM OLD.currency
     OR NEW.fulfilment_method IS DISTINCT FROM OLD.fulfilment_method
     OR NEW.expected_fulfilment_date IS DISTINCT FROM OLD.expected_fulfilment_date
     OR NEW.agreed_terms_summary IS DISTINCT FROM OLD.agreed_terms_summary
     OR NEW.revision_reason IS DISTINCT FROM OLD.revision_reason
     OR NEW.charge_breakdown IS DISTINCT FROM OLD.charge_breakdown
     OR NEW.created_by_admin_id IS DISTINCT FROM OLD.created_by_admin_id
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'Agreement terms and pricing fields are immutable; append a new version.';
  END IF;

  RETURN NEW;
END;
$$;

-- D. Remaining Stock Formula (Inside FOR UPDATE Product Lock)
-- remaining_stock := v_product.stock_quantity - COALESCE((
--   SELECT SUM(r.quantity)
--   FROM public.inventory_reservations r
--   WHERE r.product_id = v_product.id
--     AND r.status = 'held'
--     AND r.expires_at > now()
-- ), 0);
```

---

## 5. Migration Sequence & Type-Generation Checkpoints

All future database work will be executed via the Supabase CLI inside `supabase/migrations/` using sequential UTC timestamps (`YYYYMMDDHHMMSS_<snake_case>.sql`). No manual Dashboard schema edits are permitted.

| Order | Proposed Filename Pattern | Objects Created & Coupled Security | Dependencies |
| :--- | :--- | :--- | :--- |
| **1** | `YYYYMMDDHHMMSS_01_helpers_profiles_auth.sql` | `set_updated_at()`, `profiles` + RLS, `is_admin()`, `prevent_role_escalation()`, `handle_new_user()` trigger on `auth.users`, `validate_profile_contact_format` base trigger | `auth.users` |
| **2** | `YYYYMMDDHHMMSS_02_catalog_and_measurements.sql` | `categories`, `products`, `product_images`, `customer_measurements` + catalog/primary-image indexes + RLS | Group 1 (`profiles`, `is_admin`) |
| **3** | `YYYYMMDDHHMMSS_03_orders_reservations_guest_access.sql` | `orders`, `order_items`, `inventory_reservations` (unique & covering hold indexes + lifecycle lock trigger), `order_access_tokens`, `order_recovery_challenges` + RLS | Group 1, Group 2 (`products`) |
| **4** | `YYYYMMDDHHMMSS_04_custom_requests_and_attachments.sql` | `custom_requests` (100% gate `CHECK`), `custom_request_attachments`, `validate_custom_request_notification_contact()`, `validate_profile_contact_guard()` + RLS | Group 1, Group 2 (`customer_measurements`) |
| **5** | `YYYYMMDDHHMMSS_05_agreements_and_schedules.sql` | `agreements`, `agreement_versions`, deferred `current_version_id` FK, `payment_schedule_items`, immutability triggers + RLS | Group 1, Group 3 (`orders`), Group 4 (`custom_requests`) |
| **6** | `YYYYMMDDHHMMSS_06_payments_deliveries_returns_logs.sql` | `payments` (composite FK + integrity trigger), `deliveries` (payment gate trigger), `thrift_return_requests` (composite item FK), `thrift_return_evidence` (count sync trigger), `communication_logs`, `notification_logs`, `admin_audit_logs` + RLS | Groups 1–5 |
| **7** | `YYYYMMDDHHMMSS_07_storage_buckets_and_policies.sql` | `storage.buckets` inserts (5 buckets) + `storage.objects` policies for `product-media` only | Group 1 (`is_admin`) |
| **8** | `YYYYMMDDHHMMSS_08_atomic_rpcs_and_admin_bootstrap.sql` | All 11 atomic `SECURITY DEFINER` RPCs (`bootstrap_initial_admin`, `grant_admin_role`, `create_order_with_reservation`, `create_custom_request`, `update_product_stock`, `record_agreement_version`, `confirm_agreement_version`, `verify_payment`, `release_expired_reservations`, `submit_thrift_return_request`, `decide_thrift_return_request`) + explicit `REVOKE` / `GRANT` | Groups 1–7 |
| **Seed** | `supabase/seed.sql` | Structural `categories` rows only (zero fake products, zero fake orders, zero credentials) | Group 2 |

### 5.1 Type-Generation & Rollback Checkpoints
1. **Supabase Initialization Checkpoint (Step 4B)**: Initialize `supabase/config.toml` and link to the existing TIANAH EMPIRE Supabase project (no credential values stored in Git).
2. **Migration Push Checkpoint**: Apply Groups 1–8 cleanly (`supabase db push` / `supabase migration up`), confirming zero warnings or unrevoked function permissions.
3. **TypeScript Sync Checkpoint**: Run `supabase gen types typescript --linked > src/types/database.ts` immediately after Group 8 completes. Parameterize `src/lib/supabase/client.ts`, `server.ts`, and `admin.ts` with `SupabaseClient<Database>`, then verify `npm run typecheck` and `npm run lint`.
4. **Rollback Protocol**: Merged/applied migrations are strictly immutable. Production rollbacks use forward-compensating `YYYYMMDDHHMMSS_revert_<change>.sql` migrations tested in reverse dependency order.

---

## 6. Business Logic Analysis

| Domain | Architectural Mechanism & Enforcement Summary |
| :--- | :--- |
| **24h Reservations & Expiry** | `orders.reservation_expires_at` and `inventory_reservations.expires_at` are locked to `created_at + interval '24 hours'`. WhatsApp chats, unconfirmed quotes, and unverified payment claims never pause or extend holds. Vercel Cron triggers `release_expired_reservations()` every 5–15 minutes to expire holds across `pending_whatsapp` through `payment_pending`, mark orders/agreements `'expired'`, restore one-of-one availability, and log expiry; inline `expires_at > now()` guards protect between cron runs. |
| **Inventory Concurrency** | `products.stock_quantity` stores physical on-hand sellable units and is never decremented on `'held'`. All stock-touching RPCs acquire `SELECT ... FOR UPDATE` on `products` in sorted `product_id` order and compute `remaining_stock = stock_quantity - SUM(active unexpired held)`. `uq_one_active_hold_per_one_of_one` enforces mutual exclusion on one-of-one items without blocking concurrent multi-stock `ready_to_wear` reservations. |
| **Thrift vs. Custom Payments** | **Thrift**: `CHECK (order_id IS NULL OR payment_type = 'full')` + `method IN ('bank_transfer', 'manual_studio_prepayment')` bans pay-on-pickup, pay-on-delivery, and partial payments; 100% must be admin-verified within 24h before `verify_payment()` converts the hold and decrements `stock_quantity`. **Custom**: Allows `full_upfront`, `deposit_and_balance`, or `instalments` via `payment_schedule_items`, while a `CHECK` constraint blocks `in_production` until 100% (`amount_verified_minor >= agreed_total_minor`, `outstanding_balance_minor = 0`, `payment_verification_status = 'fully_verified'`). Bank details stay hidden until `agreement_confirmed`. |
| **Versioned Agreements** | Every quote, revision, or post-production amendment appends a sequential `agreement_versions` row (`v1, v2, ...`) + `payment_schedule_items`. Prior `'pending'` versions become `'superseded'`, confirmed rows freeze permanently, and price-increasing custom amendments revert `'in_production'` back to `'payment_pending'` until the new balance is verified. |
| **Measurements (Inches)** | `customer_measurements` and `custom_requests` enforce `measurement_unit = 'in'` via `CHECK`. `measurements_in` is persisted as an immutable request-time JSONB object and never included in `wa.me` links. |
| **Returns, Exchanges & Misdescribed Items** | Strict no-refund default for ordinary thrift orders alongside a separately classified `significantly_different_from_description` (`misdescribed_item`) workflow. Both require same-order `order_item_id` (composite FK), `>= 1` photo in private `return-evidence`, and evaluate the 24h window against `COALESCE(deliveries.delivered_at, deliveries.collected_at)` (`is_late_submission` flagged). `original_product_id` + `original_listing_snapshot` support side-by-side owner inspection. Zero auto-approvals, off-website manual payouts (`completed_externally`), and **no automatic reactivation** of returned one-of-one thrift garments. |
| **Guest Portal & OTP Recovery** | 256-bit CSPRNG links are stored solely as SHA-256 `token_hash` in `order_access_tokens` and exchanged into HMAC-SHA256 `HttpOnly` cookies (`GUEST_SESSION_SECRET`), validated on every request against `revoked_at` and `expires_at`. Lost links recover via `/orders/recover` using `order_number` + WhatsApp OTP (`order_recovery_challenges`: SHA-256 hashes, 10-min TTL, 5-attempt cap, single-use `consumed_at`), exposing zero order data before verification. |
| **Notifications** | Active `notification_preference` (`whatsapp_only` | `email_only` | `both`) has **no SQL or UI default**. `orders` always requires valid E.164 WhatsApp + email if `email_only`/`both`. `custom_requests` reads `profiles` via `create_custom_request` + triggers, and `profiles` blocks clearing a contact channel while active custom requests depend on it. Automated dispatch attempts log to `notification_logs` without claiming delivery. |

---

## 7. Security, Contradictions & Risk Analysis

### 7.1 Cross-Document Contradictions & Specification Gaps Found
1. **Stale "Current Disk State" Headers in Phase 1 Docs vs. Phase 2 Reality**: All 6 Phase 1 documents still state that *"Zero Next.js, Tailwind CSS, TypeScript, or Supabase migrations/code have been written"* and reference `server.mjs`, whereas Phase 2 Steps 2–3C already retired `server.mjs`, installed the Next.js 16 + Tailwind 4 + Zod + Supabase foundation, and verified `.env.local` connectivity. *(Action: Do not edit those docs in Step 4A; synchronize only if authorized later.)*
2. **`handle_new_user()` Missing from `docs/database-schema.md` §4 & `docs/workflows-and-migrations.md` §9**: `TIANAH_EMPIRE_ARCHITECTURE.md` §7.1 and `docs/security-and-rls.md` §1.1 explicitly require signup trigger `handle_new_user()` forcing `profiles.role = 'customer'`, yet `docs/database-schema.md` §4's numbered list (items 1–12) omits it. **Mitigation**: Explicitly include `handle_new_user()` in Migration 1 with null-safe `full_name` fallback.
3. **Direct Client `UPDATE`/`INSERT` RLS Ambiguity on `orders`, `custom_requests`, `agreements`, and `payments`**:
   - `docs/security-and-rls.md` notes customers may update `notification_preference` on `orders`/`custom_requests` "via validated server route", confirm `agreements`/`agreement_versions` via confirmation RPC, and insert `payments` claims "via server route".
   - **Vulnerability if implemented naively**: Granting a raw `authenticated` `UPDATE` policy on `custom_requests` (`customer_id = auth.uid()`) would let any logged-in user call PostgREST directly using `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` to overwrite `status`, `agreed_total_minor`, or `measurements_in`.
   - **Mitigation**: Restrict direct table `UPDATE` on `orders`, `custom_requests`, `agreements`, and `agreement_versions` to `public.is_admin()` (`service_role` bypasses RLS inside validated `/api/*` server routes and `SECURITY DEFINER` RPCs). On `payments`, either route claims strictly via `service_role` (`/api/payments/claim`) or enforce strict `WITH CHECK` + `BEFORE INSERT` trigger locking initial `status IN ('claimed', 'proof_submitted')` and nullifying admin verification fields.
4. **`notification_logs` Missing Parent Constraint & Profile Index**: `docs/database-schema.md` allows all three nullable FKs (`order_id`, `custom_request_id`, `profile_id`) to be `NULL` simultaneously and lacks an index on `profile_id`. **Mitigation**: Add `CHECK (num_nonnulls(order_id, custom_request_id) <= 1 AND num_nonnulls(order_id, custom_request_id, profile_id) >= 1)` and `idx_notification_logs_profile`.
5. **Unbounded JSONB Payloads on Measurements & Snapshot Columns**: `measurements_in`, `garment_measurements_in`, and `delivery_address` lack `jsonb_typeof(...) = 'object'` guards in the spec DDL. **Mitigation**: Add `jsonb_typeof` constraints in Migrations 2–6.

### 7.2 Security, Data-Integrity & Performance Risks

| Category | Specific Risk | Mitigation Strategy in Migrations |
| :--- | :--- | :--- |
| **Security (Privilege Escalation)** | New `SECURITY DEFINER` functions in `public` default to `EXECUTE` granted to `PUBLIC` (`anon` + `authenticated`). | Explicitly execute `REVOKE ALL ON FUNCTION ... FROM PUBLIC, anon, authenticated;` on **every** `SECURITY DEFINER` function, granting only `service_role` or `authenticated` (with internal `public.is_admin()` checks) as required. Pin `SET search_path = pg_catalog, public` (`auth` only where needed). |
| **Security (Auth/Admin Drift)** | `SUPABASE_SECRET_KEY` bypasses RLS (`service_role`). | Keep `SUPABASE_SECRET_KEY` strictly in `src/lib/supabase/admin.ts` (`import "server-only"`); re-verify `getUser()` + `profiles.role === 'admin'` inside `(admin)` layouts and `/api/admin/*`. |
| **Data Integrity (Cross-Table Rules)** | PostgreSQL `CHECK` constraints cannot query other tables (e.g., `deliveries` payment gate, `payments.agreement_version_id` ownership, `payment_schedule_items` total sum). | Implement dedicated `BEFORE INSERT OR UPDATE` triggers (`validate_payment_integrity`, `validate_delivery_payment_gate`) plus transactional RPC validations. |
| **Concurrency & Deadlocks** | Simultaneous multi-item thrift checkouts or concurrent `verify_payment` / `release_expired_reservations` runs can deadlock or double-decrement `stock_quantity`. | Sort `product_id`s deterministically before acquiring `SELECT ... FOR UPDATE` on `products`; never decrement `stock_quantity` on `'held'`; convert holds once in `verify_payment()`. |
| **Performance (RLS & Expiry Scans)** | Subquery-heavy RLS (`is_admin()`, `EXISTS` joins) and frequent Cron sweeps over `inventory_reservations`. | Mark `is_admin()` as `STABLE`; maintain partial covering index `idx_reservations_product_held_active`, partial `idx_reservations_held_expiry`, and parent FK indexes (`order_id`, `custom_request_id`, `customer_id`). |
| **Deployment / SCM Governance** | Runtime container lacks `.git` metadata. | Diff-review every migration and TypeScript change carefully before syncing to `Samstic/tianah-empire-storefront` and merging to `main`. |

---

## 8. Outstanding Decisions & Deferred Dependencies

The following unresolved items from Section 11 of `TIANAH_EMPIRE_ARCHITECTURE.md` and workspace readiness remain open and must **not** be silently invented in SQL or code:

1. **Legal Compliance Review (Owner / Legal)**: Formal pre-launch review of the Thrift No-Refund Default, 24-Hour Discretionary Exchange, and 24-Hour Misdescribed-Item Policies against applicable consumer-protection regulations.
2. **Transactional Email Provider Selection (Technical / Owner — Deferred to Phase 4)**: Required before automated checkout receipts, lost-link emails, and `email_only`/`both` alerts send real emails (`notification_logs` records `skipped_no_provider` until selected).
3. **WhatsApp Cloud API / OTP Provider Selection (Technical / Owner — Deferred to Phase 4)**: Required before automated WhatsApp notifications and `/orders/recover` one-time OTP delivery go live.
4. **Merchant Bank Account Configuration Store (Owner)**: Decision on storing verified TIANAH EMPIRE bank transfer details (server-only env vars vs. an admin-managed configuration table) for post-confirmation website display without hardcoding credentials in source code.
5. **Remaining Non-Supabase Environment Variables (Phases 3–5)**: `.env.local` currently holds only the 3 verified Supabase keys; before runtime flows in Phases 3–5 go live, `NEXT_PUBLIC_WHATSAPP_BUSINESS_NUMBER`, `NEXT_PUBLIC_APP_URL`, `CRON_SECRET`, and `GUEST_SESSION_SECRET` must be populated.
6. **Bucket Size / MIME Refinement for `pattern-deliverables`**: Confirm exact max file size (`5 MB` vs. `25 MB` for multi-sheet PDF/ZIP pattern packs) before executing Migration 7.
7. **Deferred Implementation Work**: `vercel.json` Cron schedule, `supabase/seed.sql` structural categories, Auth handlers, storefront/customer/admin UI routes, and unit/RLS/concurrency test suites belong to Phases 2 (Step 4B+) through 6.

---

## 9. Final Readiness Assessment

### 9.1 Information Still Needed / Confirmations Prior to Step 4B Execution
- **Owner Approval of Proposed Mitigations**: Confirm acceptance of the hardened schema additions (Section 7.1: `handle_new_user()` in Migration 1, `service_role`/RPC-mediated `orders`/`custom_requests`/`payments` mutations instead of raw client `UPDATE`, `notification_logs` parent constraint + `profile_id` index, and `jsonb_typeof` guards).
- **`pattern-deliverables` Limit Confirmation**: Confirm whether `25 MB` (`application/pdf`, `image/png`, `image/jpeg`, `application/zip`) is approved for digital pattern packs.
- **Migration Execution Path for Step 4B**: Confirm whether Step 4B will generate `supabase/config.toml` + `supabase/migrations/*.sql` in the workspace for CLI push/typegen, or whether SQL will be reviewed locally first.

### 9.2 Readiness Verdict
- **Status**: **READY FOR OWNER REVIEW** (for database schema, RLS, Storage, triggers, RPC concurrency design, and migration sequencing).
- **Gate**: No files beyond this review document have been created or altered, and no SQL has been executed. Awaiting explicit owner approval before creating `supabase/config.toml`, authoring `supabase/migrations/*.sql`, executing migrations, or regenerating `src/types/database.ts`.
