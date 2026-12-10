# TIANAH EMPIRE — Database Schema Design (WhatsApp-First Architecture)

> **Document Status**: Phase 1 Reconciled PostgreSQL Schema (Awaiting Formal Owner Approval).  
> **Master Specification**: Synchronized with `TIANAH_EMPIRE_ARCHITECTURE.md` (Single Source of Truth).  
> **Existing Workspace State**: No SQL migrations or Supabase tables exist yet. Do not create SQL migration files until Phase 1 is formally approved.

---

## 1. Schema Conventions & Financial Rules

- **Database**: Independently owned Supabase PostgreSQL (`public` schema).
- **Primary Keys**: `uuid DEFAULT gen_random_uuid()`.
- **Currency (NGN Only)**: All monetary columns store integer minor units (**kobo**, `*_minor integer`) with `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`.
- **No Invented Pricing**: Catalog items store listed NGN prices; delivery fees and custom quotes are **never** auto-invented and remain `NULL` or unconfirmed until explicitly recorded in an `agreement_versions` record and confirmed by the customer.
- **Measurement Units**: Custom fashion measurements are recorded exclusively in **inches (`in`)** (`measurement_unit text NOT NULL DEFAULT 'in' CHECK (measurement_unit = 'in')`).
- **Timestamps**: `timestamptz NOT NULL DEFAULT now()`; `updated_at` maintained automatically via `public.set_updated_at()`.

---

## 2. Entity-Relationship Overview

- `auth.users` `1 : 1` `profiles`
- `profiles` `1 : N` `customer_measurements` (inches)
- `categories` `1 : N` `products`
- `products` `1 : N` `product_images`
- `profiles` `0..1 : N` `orders` *(guest thrift orders allowed: `customer_id` nullable)*
- `orders` `1 : N` `order_items` (`product_id` → `products.id` `ON DELETE RESTRICT`, with immutable listing snapshot)
- `orders` `1 : N` `inventory_reservations` *(strict 24-hour thrift holds)*
- `orders` `1 : N` `order_access_tokens` *(SHA-256 hashed tokens for guest portal & agreement review)*
- `orders` `1 : N` `order_recovery_challenges` *(WhatsApp number ownership OTP challenges for lost-link recovery)*
- `profiles` `1 : N` `custom_requests` *(mandatory registration: `customer_id NOT NULL`)*
- `custom_requests` `1 : N` `custom_request_attachments`
- `orders` / `custom_requests` `1 : 0..1` `agreements` *(exclusive parent arc)*
- `agreements` `1 : N` `agreement_versions` *(append-only immutable quote/amendment history)*
- `agreement_versions` `1 : N` `payment_schedule_items` *(itemized payment schedule & deadlines)*
- `orders` / `custom_requests` `1 : N` `payments` *(exclusive parent arc; tied to `agreement_version_id` and optional composite-FK `payment_schedule_item_id`)*
- `orders` / `custom_requests` `1 : N` `deliveries` *(exclusive parent arc; stamps `delivered_at` / `collected_at`)*
- `orders` `1 : N` `thrift_return_requests` *(item-level via composite FK `(order_item_id, order_id)`; return, exchange, refund-exception & misdescribed-item records)*
- `thrift_return_requests` `1 : N` `thrift_return_evidence` *(mandatory photographic defect/discrepancy evidence in private `return-evidence` bucket)*
- `orders` / `custom_requests` `1 : N` `communication_logs` *(WhatsApp & portal audit timeline)*
- `orders` / `custom_requests` / `profiles` `0..1 : N` `notification_logs` *(automated notification dispatch attempts)*
- `profiles` `1 : N` `admin_audit_logs`

---

## 3. Core Tables

### 3.1 `profiles`
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE` | Supabase Auth UID |
| `full_name` | `text` | `NOT NULL` | |
| `email` | `text` | `NULL CHECK (email IS NULL OR email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$')` | Mirrored from `auth.users`; protected against clearing while active custom requests require it |
| `phone` | `text` | `NULL` | |
| `whatsapp_number` | `text` | `NULL CHECK (whatsapp_number IS NULL OR whatsapp_number ~ '^\+[1-9][0-9]{7,14}$')` | Protected against clearing while active custom requests require it |
| `notification_preference` | `text` | `NULL CHECK (notification_preference IN ('whatsapp_only', 'email_only', 'both'))` | **No default**; customer actively chooses on profile/intake |
| `role` | `text` | `NOT NULL DEFAULT 'customer' CHECK (role IN ('customer', 'admin'))` | Protected by `prevent_role_escalation` trigger |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |
| `updated_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

**Constraints & Indexes**: `idx_profiles_role (role)`; `BEFORE UPDATE` trigger prevents setting `email` or `whatsapp_number` to `NULL` while `profiles.notification_preference` or any non-terminal `custom_requests` row depends on that channel.

---

### 3.2 `customer_measurements`
Saved customer measurement profiles (mandatory **inches**).

| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `customer_id` | `uuid` | `NOT NULL REFERENCES profiles(id) ON DELETE CASCADE` | |
| `label` | `text` | `NOT NULL DEFAULT 'Primary'` | E.g., `"Bridal Fitting"` |
| `measurement_unit` | `text` | `NOT NULL DEFAULT 'in' CHECK (measurement_unit = 'in')` | Inches enforced |
| `measurements_in` | `jsonb` | `NOT NULL` | Bust, waist, hip, shoulder, length, etc. in inches |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |
| `updated_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

**Indexes**: `idx_customer_measurements_customer (customer_id)`.

---

### 3.3 `categories`, `products` & `product_images`

#### `categories`
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `name` | `text` | `NOT NULL` | |
| `slug` | `text` | `NOT NULL UNIQUE` | |
| `description` | `text` | `NULL` | |
| `sort_order` | `integer` | `NOT NULL DEFAULT 0` | |
| `is_active` | `boolean` | `NOT NULL DEFAULT true` | |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

**Index**: `idx_categories_active_sort (is_active, sort_order)`.

#### `products`
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `category_id` | `uuid` | `NULL REFERENCES categories(id) ON DELETE SET NULL` | |
| `title` | `text` | `NOT NULL` | |
| `slug` | `text` | `NOT NULL UNIQUE` | |
| `description` | `text` | `NOT NULL` | |
| `product_type` | `text` | `NOT NULL CHECK (product_type IN ('thrift', 'ready_to_wear'))` | |
| `condition_grade` | `text` | `NULL CHECK (condition_grade IN ('new_with_tags', 'mint', 'gently_used', 'vintage_fair'))` | Required for `thrift` |
| `size_label` | `text` | `NOT NULL` | |
| `garment_measurements_in` | `jsonb` | `NOT NULL DEFAULT '{}'::jsonb` | Flat garment dimensions |
| `listed_price_minor` | `integer` | `NOT NULL CHECK (listed_price_minor > 0)` | Listed NGN kobo price |
| `currency` | `text` | `NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')` | |
| `is_one_of_one` | `boolean` | `NOT NULL DEFAULT true` | |
| `stock_quantity` | `integer` | `NOT NULL DEFAULT 1 CHECK (stock_quantity >= 0)` | **Authoritative physical on-hand sellable stock**; never decremented while merely `'held'`, decremented only upon `'converted'` verified payment |
| `status` | `text` | `NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'active', 'reserved', 'sold', 'archived'))` | One-of-one shifts `'active'`→`'reserved'` while held; multi-stock stays `'active'` until physical `stock_quantity = 0`; returned thrift pieces require manual admin inspection |
| `published_at` | `timestamptz` | `NULL` | |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |
| `updated_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Table Constraints**: `CHECK (product_type <> 'thrift' OR condition_grade IS NOT NULL)`, `CHECK (NOT is_one_of_one OR stock_quantity <= 1)`.
- **Indexes**: Unique on `slug`; partial `idx_products_active_catalog (category_id, created_at DESC) WHERE status = 'active'`; `idx_products_status (status, updated_at DESC)`.

#### `product_images`
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `product_id` | `uuid` | `NOT NULL REFERENCES products(id) ON DELETE CASCADE` | |
| `storage_path` | `text` | `NOT NULL` | Inside public `product-media` |
| `alt_text` | `text` | `NULL` | |
| `sort_order` | `integer` | `NOT NULL DEFAULT 0` | |
| `is_primary` | `boolean` | `NOT NULL DEFAULT false` | |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Indexes**: Partial unique `uq_product_primary_image ON product_images (product_id) WHERE is_primary = true`; `idx_product_images_product (product_id, sort_order)`.

---

### 3.4 `orders`, `order_items`, `inventory_reservations`, `order_access_tokens` & `order_recovery_challenges`

#### `orders` (Guest-Capable Thrift Order Requests)
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `order_number` | `text` | `NOT NULL UNIQUE` | `TE-ORD-YYYYMMDD-XXXX` |
| `customer_id` | `uuid` | `NULL REFERENCES profiles(id) ON DELETE SET NULL` | Nullable for guest orders |
| `customer_name` | `text` | `NOT NULL` | |
| `customer_email` | `text` | `NULL` | Required if `notification_preference IN ('email_only', 'both')` |
| `customer_whatsapp` | `text` | `NOT NULL` | Used for WhatsApp coordination & lost-link OTP verification |
| `notification_preference` | `text` | `NOT NULL CHECK (notification_preference IN ('whatsapp_only', 'email_only', 'both'))` | **No SQL default**; customer actively chooses; editable later |
| `requested_fulfilment_preference` | `text` | `NOT NULL DEFAULT 'delivery' CHECK (requested_fulfilment_preference IN ('delivery', 'pickup'))` | Initial customer preference; confirmed via WhatsApp + agreement |
| `delivery_address` | `jsonb` | `NULL` | Private; **never** sent in `wa.me` URLs |
| `listed_subtotal_minor` | `integer` | `NOT NULL CHECK (listed_subtotal_minor > 0)` | Sum of listed prices at request time |
| `agreed_total_minor` | `integer` | `NULL CHECK (agreed_total_minor IS NULL OR agreed_total_minor >= 0)` | Populated on agreement confirmation (includes agreed delivery fee) |
| `currency` | `text` | `NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')` | |
| `reservation_expires_at` | `timestamptz` | `NOT NULL` | Immutable `created_at + interval '24 hours'` (never paused/extended) |
| `expired_at` | `timestamptz` | `NULL` | Recorded when automatic 24-hour reservation expires |
| `status` | `text` | `NOT NULL DEFAULT 'pending_whatsapp' CHECK (status IN ('pending_whatsapp', 'negotiating', 'agreement_pending', 'agreement_confirmed', 'payment_pending', 'payment_verified', 'in_fulfilment', 'dispatched', 'ready_for_pickup', 'completed', 'expired', 'cancelled'))` | |
| `whatsapp_handoff_at` | `timestamptz` | `NULL` | Logged only; never proves sent/agreed |
| `returns_policy_acknowledged_at` | `timestamptz` | `NOT NULL` | Proves pre-order display & acknowledgment of thrift policies |
| `customer_notes` | `text` | `NULL` | |
| `admin_notes` | `text` | `NULL` | Internal only |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |
| `updated_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Constraints & Indexes**:
  - `CHECK (status <> 'expired' OR expired_at IS NOT NULL)`
  - `CHECK (reservation_expires_at = created_at + interval '24 hours')`
  - `CHECK (customer_whatsapp ~ '^\+[1-9][0-9]{7,14}$')` and `CHECK (notification_preference <> 'whatsapp_only' OR customer_whatsapp ~ '^\+[1-9][0-9]{7,14}$')` *(valid E.164 WhatsApp required across thrift orders)*
  - `CHECK (notification_preference NOT IN ('email_only', 'both') OR (customer_email IS NOT NULL AND customer_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'))` *(valid email required when choosing `email_only` or `both`)*
  - Unique on `order_number`; `idx_orders_customer (customer_id, created_at DESC)`; `idx_orders_status (status, reservation_expires_at)`.

#### `order_items` (With Immutable Listing Snapshot for Dispute Review)
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `order_id` | `uuid` | `NOT NULL REFERENCES orders(id) ON DELETE CASCADE` | |
| `product_id` | `uuid` | `NOT NULL REFERENCES products(id) ON DELETE RESTRICT` | Canonical original listing reference |
| `product_slug_snapshot` | `text` | `NOT NULL` | Preserved listing slug at order time |
| `product_title_snapshot` | `text` | `NOT NULL` | Preserved advertised title |
| `description_snapshot` | `text` | `NOT NULL` | Preserved advertised description for owner dispute review |
| `condition_grade_snapshot` | `text` | `NULL` | Preserved advertised condition grade |
| `size_label_snapshot` | `text` | `NOT NULL` | Preserved size label |
| `garment_measurements_in_snapshot` | `jsonb` | `NOT NULL DEFAULT '{}'::jsonb` | Preserved advertised dimensions |
| `primary_image_path_snapshot` | `text` | `NULL` | Preserved primary listing photo reference |
| `listed_unit_price_minor_snapshot` | `integer` | `NOT NULL CHECK (listed_unit_price_minor_snapshot > 0)` | |
| `quantity` | `integer` | `NOT NULL CHECK (quantity > 0)` | |
| `listed_line_total_minor` | `integer` | `NOT NULL CHECK (listed_line_total_minor = listed_unit_price_minor_snapshot * quantity)` | |

- **Unique Constraints**: `UNIQUE (order_id, product_id)`, `UNIQUE (id, order_id)` *(enforces composite FK integrity from `thrift_return_requests`)*.

#### `inventory_reservations` (Strict Non-Extendable 24-Hour Thrift Holds)
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `order_id` | `uuid` | `NOT NULL REFERENCES orders(id) ON DELETE CASCADE` | |
| `product_id` | `uuid` | `NOT NULL REFERENCES products(id) ON DELETE CASCADE` | |
| `is_one_of_one` | `boolean` | `NOT NULL` | Copied from `products.is_one_of_one` |
| `quantity` | `integer` | `NOT NULL CHECK (quantity > 0)` | `1` for one-of-one items |
| `status` | `text` | `NOT NULL DEFAULT 'held' CHECK (status IN ('held', 'converted', 'released', 'expired'))` | Terminal states locked by trigger |
| `expires_at` | `timestamptz` | `NOT NULL` | Immutable `created_at + interval '24 hours'` |
| `expired_at` | `timestamptz` | `NULL` | Populated when automatic 24h expiry triggers |
| `expiry_notified_at` | `timestamptz` | `NULL` | Timestamp customer expiry notification dispatched |
| `resolved_at` | `timestamptz` | `NULL` | Conversion, release, or expiry timestamp |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Constraints & Indexes**:
  - `UNIQUE (order_id, product_id)`.
  - `CHECK (expires_at = created_at + interval '24 hours')` — enforces non-extendable 24-hour duration.
  - `CHECK (NOT is_one_of_one OR quantity = 1)`.
  - `CHECK (status <> 'expired' OR (expired_at IS NOT NULL AND resolved_at IS NOT NULL))`.
  - Partial unique index `uq_one_active_hold_per_one_of_one ON inventory_reservations (product_id) WHERE status = 'held' AND is_one_of_one = true` *(prevents concurrent holds on one-of-one thrift items without blocking concurrent multi-stock `ready_to_wear` holds)*.
  - Covering index `idx_reservations_product_held_active ON inventory_reservations (product_id, expires_at) INCLUDE (quantity) WHERE status = 'held'` *(fast atomic aggregation of active unexpired held quantities)*.
  - Partial index `idx_reservations_held_expiry (expires_at) WHERE status = 'held'`.
- **Authoritative Allocation Formula**:
  - `remaining_stock = products.stock_quantity - COALESCE((SELECT SUM(quantity) FROM inventory_reservations WHERE product_id = $1 AND status = 'held' AND expires_at > now()), 0)`
  - Enforced under `SELECT ... FOR UPDATE` on `products`: `requested_quantity <= remaining_stock`. Expired holds (`expires_at <= now()`) never consume `remaining_stock`, and physical `stock_quantity` is never double-counted or decremented before verified sale.

#### `order_access_tokens` (Secure Guest Order Tracking, Confirmation & Return Intake)
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `order_id` | `uuid` | `NOT NULL REFERENCES orders(id) ON DELETE CASCADE` | Guest order portal & agreement confirmation access |
| `token_hash` | `text` | `NOT NULL UNIQUE` | SHA-256 of CSPRNG 256-bit token |
| `scope` | `text` | `NOT NULL DEFAULT 'order_portal' CHECK (scope IN ('order_portal', 'agreement_review'))` | `order_portal` permits tracking, claims & 24h returns; `agreement_review` is scoped to quote confirmation |
| `expires_at` | `timestamptz` | `NOT NULL` | Portal tokens extend through the post-delivery 24h return window; review tokens expire on order/version finality |
| `revoked_at` | `timestamptz` | `NULL` | Checked on every guest session request |
| `last_used_at` | `timestamptz` | `NULL` | |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Indexes**: `idx_order_access_tokens_order (order_id, scope)`.

#### `order_recovery_challenges` (Guest Lost-Link WhatsApp OTP Verification)
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `order_id` | `uuid` | `NOT NULL REFERENCES orders(id) ON DELETE CASCADE` | |
| `whatsapp_number_hash` | `text` | `NOT NULL` | SHA-256 of normalized E.164 WhatsApp number verified against `orders.customer_whatsapp` |
| `otp_hash` | `text` | `NOT NULL` | SHA-256 of single-use verification code |
| `attempt_count` | `integer` | `NOT NULL DEFAULT 0 CHECK (attempt_count >= 0 AND attempt_count <= 5)` | Locked after 5 failed verification attempts |
| `expires_at` | `timestamptz` | `NOT NULL` | 10-minute TTL |
| `consumed_at` | `timestamptz` | `NULL` | Single-use atomic stamp preventing OTP replay |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Indexes**: `idx_order_recovery_order (order_id, created_at DESC)`.

---

### 3.5 `custom_requests` & `custom_request_attachments`

#### `custom_requests` (Mandatory Registration, Inches Only)
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `request_number` | `text` | `NOT NULL UNIQUE` | `TE-CUS-YYYYMMDD-XXXX` |
| `customer_id` | `uuid` | `NOT NULL REFERENCES profiles(id) ON DELETE RESTRICT` | **Registration mandatory** |
| `saved_measurement_id` | `uuid` | `NULL REFERENCES customer_measurements(id) ON DELETE SET NULL` | Optional origin profile |
| `notification_preference` | `text` | `NOT NULL CHECK (notification_preference IN ('whatsapp_only', 'email_only', 'both'))` | **No SQL default**; customer actively chooses; editable via `/account` |
| `service_type` | `text` | `NOT NULL CHECK (service_type IN ('custom_dressmaking', 'pattern_drafting'))` | |
| `deliverable_type` | `text` | `NOT NULL CHECK (deliverable_type IN ('physical_garment', 'digital_pattern', 'physical_pattern', 'digital_and_physical_pattern'))` | Supports digital & physical patterns |
| `garment_type` | `text` | `NOT NULL` | |
| `style_notes` | `text` | `NOT NULL` | |
| `fabric_notes` | `text` | `NULL` | |
| `measurement_unit` | `text` | `NOT NULL DEFAULT 'in' CHECK (measurement_unit = 'in')` | **Inches enforced** |
| `measurements_in` | `jsonb` | `NOT NULL` | Immutable request-time snapshot; **never** sent in `wa.me` URLs |
| `desired_date` | `date` | `NULL` | |
| `agreed_total_minor` | `integer` | `NULL CHECK (agreed_total_minor IS NULL OR agreed_total_minor >= 0)` | Includes agreed delivery fee |
| `amount_verified_minor` | `integer` | `NOT NULL DEFAULT 0 CHECK (amount_verified_minor >= 0)` | Sum of admin-verified NGN payments received |
| `outstanding_balance_minor` | `integer` | `NOT NULL DEFAULT 0 CHECK (outstanding_balance_minor >= 0)` | `GREATEST(COALESCE(agreed_total_minor, 0) - amount_verified_minor, 0)` |
| `payment_verification_status` | `text` | `NOT NULL DEFAULT 'unpaid' CHECK (payment_verification_status IN ('unpaid', 'partially_verified', 'fully_verified'))` | Must be `'fully_verified'` before `in_production` |
| `next_payment_deadline` | `date` | `NULL` | Next unpaid milestone deadline |
| `currency` | `text` | `NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')` | |
| `status` | `text` | `NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted', 'negotiating', 'agreement_pending', 'agreement_confirmed', 'payment_pending', 'in_production', 'fitting_ready', 'ready_for_delivery', 'completed', 'declined', 'cancelled'))` | |
| `admin_notes` | `text` | `NULL` | |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |
| `updated_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Constraints**:
  - `CHECK (service_type <> 'custom_dressmaking' OR deliverable_type = 'physical_garment')`
  - `CHECK (service_type <> 'pattern_drafting' OR deliverable_type IN ('digital_pattern', 'physical_pattern', 'digital_and_physical_pattern'))`
  - `CHECK (status NOT IN ('in_production', 'fitting_ready', 'ready_for_delivery', 'completed') OR (agreed_total_minor IS NOT NULL AND amount_verified_minor >= agreed_total_minor AND outstanding_balance_minor = 0 AND payment_verification_status = 'fully_verified'))` — **Production Gate: 100% of agreed amount must be verified before production starts**.
- **Notification Contact Validation Across `custom_requests` and `profiles` (No Redundant Columns)**:
  - Because `custom_requests.customer_id` is `NOT NULL REFERENCES profiles(id)`, authoritative customer contact details live on `profiles` rather than duplicating contact columns onto `custom_requests`.
  - Uniform validation across `orders` and `custom_requests` (no default preference): `whatsapp_only` requires valid E.164 `profiles.whatsapp_number`; `email_only` requires valid `profiles.email`; `both` requires both valid `profiles.whatsapp_number` and valid `profiles.email`.
  - Enforced atomically by: (1) Zod server validation + `create_custom_request(...)` locking `profiles` `FOR UPDATE`, (2) PostgreSQL `BEFORE INSERT OR UPDATE OF notification_preference, customer_id` trigger on `custom_requests`, and (3) `BEFORE UPDATE` trigger on `profiles` preventing clearing `email` or `whatsapp_number` while active `custom_requests` or `profiles.notification_preference` depend on that channel.
- **Indexes**: Unique on `request_number`; `idx_custom_requests_customer (customer_id, created_at DESC)`; `idx_custom_requests_status (status, created_at DESC)`.

#### `custom_request_attachments`
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `custom_request_id` | `uuid` | `NOT NULL REFERENCES custom_requests(id) ON DELETE CASCADE` | |
| `storage_path` | `text` | `NOT NULL` | Private `custom-references` bucket |
| `file_type` | `text` | `NOT NULL` | |
| `file_size_bytes` | `integer` | `NOT NULL CHECK (file_size_bytes > 0)` | |
| `uploaded_by` | `uuid` | `NOT NULL REFERENCES profiles(id) ON DELETE RESTRICT` | |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

---

### 3.6 `agreements`, `agreement_versions` & `payment_schedule_items`

#### `agreements`
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `order_id` | `uuid` | `NULL UNIQUE REFERENCES orders(id) ON DELETE CASCADE` | |
| `custom_request_id` | `uuid` | `NULL UNIQUE REFERENCES custom_requests(id) ON DELETE CASCADE` | |
| `current_version_id` | `uuid` | `NULL` | DEFERRABLE FK to `agreement_versions(id)` added via `ALTER TABLE` |
| `status` | `text` | `NOT NULL DEFAULT 'pending_customer_confirmation' CHECK (status IN ('pending_customer_confirmation', 'confirmed', 'declined', 'superseded', 'expired', 'cancelled'))` | |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |
| `updated_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Constraint**: `CHECK ((order_id IS NOT NULL AND custom_request_id IS NULL) OR (order_id IS NULL AND custom_request_id IS NOT NULL))`.

#### `agreement_versions` (Append-Only Immutable History)
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `agreement_id` | `uuid` | `NOT NULL REFERENCES agreements(id) ON DELETE CASCADE` | |
| `version_number` | `integer` | `NOT NULL CHECK (version_number >= 1)` | Sequential per agreement |
| `quote_kind` | `text` | `NOT NULL CHECK (quote_kind IN ('original', 'revised', 'amendment'))` | |
| `base_price_minor` | `integer` | `NOT NULL CHECK (base_price_minor >= 0)` | Negotiated product/service price (NGN kobo) |
| `additional_charges_minor` | `integer` | `NOT NULL DEFAULT 0 CHECK (additional_charges_minor >= 0)` | Materials, rush fee, sizing extras |
| `amendment_fee_minor` | `integer` | `NOT NULL DEFAULT 0 CHECK (amendment_fee_minor >= 0)` | Post-quote scope change fee |
| `delivery_fee_minor` | `integer` | `NOT NULL DEFAULT 0 CHECK (delivery_fee_minor >= 0)` | Negotiated delivery fee (0 for pickup/digital) |
| `total_agreed_minor` | `integer` | `NOT NULL CHECK (total_agreed_minor = base_price_minor + additional_charges_minor + amendment_fee_minor + delivery_fee_minor)` | Authoritative NGN total |
| `payment_arrangement` | `text` | `NOT NULL DEFAULT 'full_upfront' CHECK (payment_arrangement IN ('full_upfront', 'deposit_and_balance', 'instalments'))` | Custom requests support all 3; thrift orders enforce `'full_upfront'` |
| `payment_deadline` | `date` | `NULL` | Final payment deadline for agreed balance |
| `currency` | `text` | `NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')` | |
| `fulfilment_method` | `text` | `NOT NULL CHECK (fulfilment_method IN ('delivery', 'pickup', 'digital_delivery', 'digital_and_physical'))` | |
| `expected_fulfilment_date` | `date` | `NOT NULL` | Agreed target date |
| `agreed_terms_summary` | `text` | `NOT NULL` | Human-readable WhatsApp terms summary |
| `revision_reason` | `text` | `NULL` | Required when `version_number > 1` |
| `charge_breakdown` | `jsonb` | `NOT NULL DEFAULT '[]'::jsonb` | Optional itemized line adjustments |
| `created_by_admin_id` | `uuid` | `NOT NULL REFERENCES profiles(id) ON DELETE RESTRICT` | Admin who recorded terms |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |
| `customer_decision` | `text` | `NOT NULL DEFAULT 'pending' CHECK (customer_decision IN ('pending', 'confirmed', 'declined', 'superseded'))` | |
| `confirmed_by_customer_id` | `uuid` | `NULL REFERENCES profiles(id) ON DELETE SET NULL` | Set for registered users |
| `confirmed_via` | `text` | `NULL CHECK (confirmed_via IN ('authenticated_portal', 'secure_guest_link'))` | |
| `customer_decided_at` | `timestamptz` | `NULL` | |
| `customer_decision_note` | `text` | `NULL` | |

- **Immutability & Uniqueness**:
  - `UNIQUE (agreement_id, version_number)`.
  - `CHECK (version_number = 1 OR revision_reason IS NOT NULL)`.
  - Database `BEFORE UPDATE` trigger prevents altering any pricing, payment arrangement/deadline, terms, `created_by_admin_id`, or `created_at` columns—only `customer_decision` transitioning from `'pending'` → `'confirmed' | 'declined' | 'superseded'` (with confirmation metadata) is permitted once, after which the row is completely frozen.

#### `payment_schedule_items` (Negotiated Payment Schedule & Deadlines)
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `agreement_version_id` | `uuid` | `NOT NULL REFERENCES agreement_versions(id) ON DELETE CASCADE` | Immutable once version confirmed/superseded |
| `installment_number` | `integer` | `NOT NULL CHECK (installment_number >= 1)` | Sequential milestone order |
| `label` | `text` | `NOT NULL` | E.g., `"Deposit"`, `"2nd Instalment"`, `"Final Balance"`, `"Full Upfront"` |
| `amount_minor` | `integer` | `NOT NULL CHECK (amount_minor > 0)` | Scheduled NGN kobo amount |
| `currency` | `text` | `NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')` | |
| `due_date` | `date` | `NOT NULL` | Milestone payment deadline |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Constraints & Indexes**: `UNIQUE (agreement_version_id, installment_number)`, `UNIQUE (id, agreement_version_id)` *(supports composite FK from `payments`)*, `idx_payment_schedule_version (agreement_version_id, due_date)`. Trigger/RPC enforces sum of `amount_minor` equals `agreement_versions.total_agreed_minor` for custom fashion schedules.

---

### 3.7 `payments`, `deliveries`, `thrift_return_requests`, `communication_logs`, `notification_logs` & `admin_audit_logs`

#### `payments`
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `order_id` | `uuid` | `NULL REFERENCES orders(id) ON DELETE CASCADE` | |
| `custom_request_id` | `uuid` | `NULL REFERENCES custom_requests(id) ON DELETE CASCADE` | |
| `agreement_version_id` | `uuid` | `NOT NULL REFERENCES agreement_versions(id) ON DELETE RESTRICT` | Tied to confirmed terms |
| `payment_schedule_item_id` | `uuid` | `NULL` | Composite FK `(payment_schedule_item_id, agreement_version_id)` → `payment_schedule_items(id, agreement_version_id)` |
| `payment_type` | `text` | `NOT NULL CHECK (payment_type IN ('full', 'deposit', 'instalment', 'balance', 'amendment_extra'))` | Thrift orders require `'full'` only |
| `method` | `text` | `NOT NULL DEFAULT 'bank_transfer' CHECK (method IN ('bank_transfer', 'manual_studio_prepayment'))` | Pay-on-pickup and pay-on-delivery are strictly prohibited |
| `amount_minor` | `integer` | `NOT NULL CHECK (amount_minor > 0)` | NGN kobo |
| `currency` | `text` | `NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')` | |
| `status` | `text` | `NOT NULL DEFAULT 'claimed' CHECK (status IN ('claimed', 'proof_submitted', 'verified', 'rejected', 'refunded'))` | **Claims ≠ Verified** |
| `customer_claim_reference` | `text` | `NULL` | Reference reported by customer |
| `proof_storage_path` | `text` | `NULL` | Private `payment-proofs` bucket |
| `recorded_by_admin_id` | `uuid` | `NULL REFERENCES profiles(id) ON DELETE SET NULL` | Set when admin uploads WhatsApp-received payment evidence |
| `verified_by_admin_id` | `uuid` | `NULL REFERENCES profiles(id) ON DELETE SET NULL` | **Authorized admin only** |
| `verified_at` | `timestamptz` | `NULL` | |
| `verification_note` | `text` | `NULL` | |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |
| `updated_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Constraints & Triggers**:
  - `CHECK ((order_id IS NOT NULL AND custom_request_id IS NULL) OR (order_id IS NULL AND custom_request_id IS NOT NULL))`
  - `CHECK (order_id IS NULL OR payment_type = 'full')` *(enforces 100% full thrift payment; no partial-payment exceptions)*
  - Composite `FOREIGN KEY (payment_schedule_item_id, agreement_version_id) REFERENCES payment_schedule_items(id, agreement_version_id)`
  - Trigger verifies `agreement_version_id` belongs to the matching `order_id` or `custom_request_id`, enforces `amount_minor = agreed_total_minor` on thrift orders, rejects claims/verifications on expired thrift holds, and checks `verified_by_admin_id` has `role = 'admin'`.
  - `CHECK (status <> 'verified' OR (verified_by_admin_id IS NOT NULL AND verified_at IS NOT NULL))`

#### `deliveries`
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `order_id` | `uuid` | `NULL REFERENCES orders(id) ON DELETE CASCADE` | |
| `custom_request_id` | `uuid` | `NULL REFERENCES custom_requests(id) ON DELETE CASCADE` | |
| `agreement_version_id` | `uuid` | `NOT NULL REFERENCES agreement_versions(id) ON DELETE RESTRICT` | |
| `fulfilment_method` | `text` | `NOT NULL CHECK (fulfilment_method IN ('delivery', 'pickup', 'digital_delivery', 'digital_and_physical'))` | |
| `status` | `text` | `NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'preparing', 'ready_for_pickup', 'dispatched', 'digital_delivered', 'delivered', 'collected', 'failed'))` | |
| `courier_name` | `text` | `NULL` | Physical dispatch |
| `tracking_reference` | `text` | `NULL` | |
| `digital_asset_storage_path` | `text` | `NULL` | Private `pattern-deliverables` path |
| `dispatched_at` | `timestamptz` | `NULL` | |
| `delivered_at` | `timestamptz` | `NULL` | Courier delivery receipt timestamp (starts 24h exchange window) |
| `collected_at` | `timestamptz` | `NULL` | Studio pickup collection timestamp (starts 24h exchange window) |
| `updated_by_admin_id` | `uuid` | `NULL REFERENCES profiles(id) ON DELETE SET NULL` | |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |
| `updated_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Constraints**: Exclusive `order_id` XOR `custom_request_id`; `CHECK (status <> 'delivered' OR delivered_at IS NOT NULL)`; `CHECK (status <> 'collected' OR collected_at IS NOT NULL)`. Transitions to `'ready_for_pickup'`, `'dispatched'`, `'delivered'`, or `'collected'` on thrift orders are blocked until payment is verified.

#### `thrift_return_requests` (No-Refund Default, 24h Exchange Window & Misdescribed-Item Policy)
Records customer return, exchange, voluntary refund-exception, and **significantly-different-from-advertised-description** complaints plus manual owner decisions. Financial payouts and physical exchanges occur outside the website, and returned one-of-one items require manual admin inspection (never auto-reactivated).

| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `request_number` | `text` | `NOT NULL UNIQUE` | `TE-RET-YYYYMMDD-XXXX` |
| `order_id` | `uuid` | `NOT NULL REFERENCES orders(id) ON DELETE RESTRICT` | Delivered or collected thrift order |
| `order_item_id` | `uuid` | `NULL` | Composite FK `(order_item_id, order_id)` → `order_items(id, order_id)`; **required `NOT NULL`** for item-level exchanges & misdescribed-item complaints |
| `original_product_id` | `uuid` | `NULL REFERENCES products(id) ON DELETE RESTRICT` | Original advertised product listing reference (`order_items.product_id`) |
| `original_listing_snapshot` | `jsonb` | `NOT NULL DEFAULT '{}'::jsonb` | Immutable snapshot of original listing for owner comparison |
| `customer_id` | `uuid` | `NULL REFERENCES profiles(id) ON DELETE SET NULL` | Set if registered customer |
| `customer_name` | `text` | `NOT NULL` | |
| `customer_whatsapp` | `text` | `NOT NULL` | |
| `claim_category` | `text` | `NOT NULL CHECK (claim_category IN ('change_of_mind', 'general_exchange', 'significantly_different_from_description'))` | Explicitly separates misdescribed-item complaints from ordinary change-of-mind requests |
| `request_type` | `text` | `NOT NULL CHECK (request_type IN ('return', 'exchange', 'refund_exception', 'misdescribed_item'))` | |
| `requested_resolution` | `text` | `NULL CHECK (requested_resolution IS NULL OR requested_resolution IN ('exchange', 'refund', 'owner_determination'))` | Customer preference; owner determines final resolution |
| `customer_reason` | `text` | `NOT NULL` | Complaint details / return explanation |
| `delivered_or_collected_at` | `timestamptz` | `NOT NULL` | Snapshot of `COALESCE(deliveries.delivered_at, deliveries.collected_at)` |
| `exchange_deadline_at` | `timestamptz` | `NOT NULL` | `delivered_or_collected_at + interval '24 hours'` |
| `submitted_within_24h` | `boolean` | `NOT NULL` | `created_at <= exchange_deadline_at` |
| `is_late_submission` | `boolean` | `NOT NULL DEFAULT false` | `NOT submitted_within_24h`; flagged for policy review/rejection |
| `evidence_count` | `integer` | `NOT NULL DEFAULT 0 CHECK (evidence_count >= 0)` | Count of attached defect/discrepancy photographs |
| `status` | `text` | `NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted', 'under_review', 'approved_exchange', 'approved_refund_exception', 'approved_misdescribed_exchange', 'approved_misdescribed_refund', 'declined', 'completed_externally', 'cancelled'))` | Never auto-approved |
| `returned_item_condition_notes` | `text` | `NULL` | Admin inspection notes on returned garment condition |
| `exchange_replacement_product_id` | `uuid` | `NULL REFERENCES products(id) ON DELETE SET NULL` | Subject to availability & owner discretion |
| `decision_reason` | `text` | `NULL` | Mandatory when owner records a decision |
| `approved_amount_minor` | `integer` | `NULL CHECK (approved_amount_minor IS NULL OR approved_amount_minor > 0)` | NGN kobo; populated only when owner approves refund or voluntary refund exception |
| `currency` | `text` | `NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')` | |
| `decided_by_admin_id` | `uuid` | `NULL REFERENCES profiles(id) ON DELETE SET NULL` | Responsible administrator |
| `decided_at` | `timestamptz` | `NULL` | Decision timestamp |
| `completed_externally_at` | `timestamptz` | `NULL` | When off-site manual refund/exchange completed |
| `external_handling_note` | `text` | `NULL` | Manual transfer/exchange reference outside website |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | Submission timestamp |
| `updated_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Constraints & Indexes**:
  - Composite `FOREIGN KEY (order_item_id, order_id) REFERENCES order_items(id, order_id)` *(prevents cross-order item spoofing)*.
  - `CHECK (claim_category NOT IN ('general_exchange', 'significantly_different_from_description') AND request_type NOT IN ('exchange', 'misdescribed_item') OR order_item_id IS NOT NULL)` *(requires `order_item_id` for all item-level exchanges and misdescribed-item complaints)*.
  - `CHECK (exchange_deadline_at = delivered_or_collected_at + interval '24 hours')`.
  - `CHECK (is_late_submission = NOT submitted_within_24h)`.
  - `CHECK (claim_category <> 'significantly_different_from_description' OR (request_type = 'misdescribed_item' AND order_item_id IS NOT NULL AND original_product_id IS NOT NULL))`.
  - `CHECK ((request_type NOT IN ('exchange', 'misdescribed_item') AND claim_category <> 'significantly_different_from_description') OR evidence_count >= 1)` — **blocks incomplete exchange requests and misdescribed-item complaints lacking photographs at DB layer**.
  - `CHECK (status NOT IN ('approved_exchange', 'approved_refund_exception', 'approved_misdescribed_exchange', 'approved_misdescribed_refund', 'declined', 'completed_externally') OR (decided_by_admin_id IS NOT NULL AND decided_at IS NOT NULL AND decision_reason IS NOT NULL))`.
  - `CHECK (status NOT IN ('approved_refund_exception', 'approved_misdescribed_refund') OR approved_amount_minor IS NOT NULL)`.
  - `CHECK (status NOT IN ('submitted', 'under_review', 'approved_exchange', 'approved_misdescribed_exchange', 'declined', 'cancelled') OR approved_amount_minor IS NULL)`.
  - Unique index on `request_number`; `idx_thrift_returns_order (order_id, created_at DESC)`; `idx_thrift_returns_status (claim_category, status, is_late_submission, created_at DESC)`.

#### `thrift_return_evidence`
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `return_request_id` | `uuid` | `NOT NULL REFERENCES thrift_return_requests(id) ON DELETE CASCADE` | |
| `order_id` | `uuid` | `NOT NULL REFERENCES orders(id) ON DELETE RESTRICT` | Order-scoped ownership verification |
| `storage_path` | `text` | `NOT NULL UNIQUE` | Inside private `return-evidence` bucket |
| `mime_type` | `text` | `NOT NULL CHECK (mime_type IN ('image/jpeg', 'image/png', 'image/webp'))` | Validated image formats only |
| `file_size_bytes` | `integer` | `NOT NULL CHECK (file_size_bytes > 0)` | |
| `uploaded_by_profile_id` | `uuid` | `NULL REFERENCES profiles(id) ON DELETE SET NULL` | Set if authenticated customer |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Indexes**: `idx_return_evidence_request (return_request_id)`, `idx_return_evidence_order (order_id)`.

#### `communication_logs`
Append-only operational communication history (WhatsApp interactions + portal events).

| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `order_id` | `uuid` | `NULL REFERENCES orders(id) ON DELETE CASCADE` | |
| `custom_request_id` | `uuid` | `NULL REFERENCES custom_requests(id) ON DELETE CASCADE` | |
| `channel` | `text` | `NOT NULL CHECK (channel IN ('whatsapp', 'website_portal', 'internal_note'))` | |
| `event_type` | `text` | `NOT NULL` | E.g., `whatsapp_link_opened`, `reservation_expired`, `agreement_confirmed`, `payment_verified`, `return_requested` |
| `summary` | `text` | `NOT NULL` | |
| `actor_profile_id` | `uuid` | `NULL REFERENCES profiles(id) ON DELETE SET NULL` | |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Constraint**: Exclusive `order_id` XOR `custom_request_id`.
- **Indexes**: `idx_comm_logs_order (order_id, created_at DESC)`, `idx_comm_logs_custom (custom_request_id, created_at DESC)`.

#### `notification_logs`
Tracks automated outbound notification attempts cleanly without assuming delivery.

| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `order_id` | `uuid` | `NULL REFERENCES orders(id) ON DELETE CASCADE` | |
| `custom_request_id` | `uuid` | `NULL REFERENCES custom_requests(id) ON DELETE CASCADE` | |
| `profile_id` | `uuid` | `NULL REFERENCES profiles(id) ON DELETE SET NULL` | |
| `channel` | `text` | `NOT NULL CHECK (channel IN ('whatsapp', 'email'))` | |
| `event_type` | `text` | `NOT NULL` | E.g., `order_created`, `agreement_ready`, `reservation_expired`, `recovery_otp` |
| `attempt_status` | `text` | `NOT NULL CHECK (attempt_status IN ('queued', 'sent_to_provider', 'failed', 'skipped_no_provider'))` | Never asserts confirmed delivery solely from sending |
| `provider_name` | `text` | `NULL` | Populated only once provider is selected |
| `provider_message_id` | `text` | `NULL` | |
| `error_message` | `text` | `NULL` | |
| `attempted_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Indexes**: `idx_notification_logs_order (order_id, attempted_at DESC)`, `idx_notification_logs_custom (custom_request_id, attempted_at DESC)`.

#### `admin_audit_logs`
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `actor_id` | `uuid` | `NOT NULL REFERENCES profiles(id) ON DELETE RESTRICT` | |
| `action` | `text` | `NOT NULL` | E.g., `admin.bootstrapped`, `payment.verified`, `product.post_return_inspected` |
| `entity_type` | `text` | `NOT NULL` | |
| `entity_id` | `uuid` | `NOT NULL` | |
| `changes` | `jsonb` | `NOT NULL DEFAULT '{}'::jsonb` | |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

---

## 4. Required Atomic Database Functions (Proposed RPCs & Triggers)
1. `public.is_admin() RETURNS boolean` (`SECURITY DEFINER`, `STABLE`, `SET search_path = pg_catalog, public`).
2. `public.prevent_role_escalation()`: `BEFORE UPDATE` trigger on `profiles` denying any change to `role` unless `auth.role() = 'service_role'` OR `public.is_admin()`.
3. `public.bootstrap_initial_admin()` (`SECURITY DEFINER`, `SET search_path = pg_catalog, public, auth`):
   - **Execution Permissions**: `REVOKE ALL ON FUNCTION public.bootstrap_initial_admin() FROM PUBLIC, anon, authenticated;` and `GRANT EXECUTE ON FUNCTION public.bootstrap_initial_admin() TO service_role;` (never callable from browser clients).
   - **Transactional Guard**: Acquires advisory lock, verifies `lower(email) = 'seyontovisode2@gmail.com'` with `auth.users.email_confirmed_at IS NOT NULL`, verifies zero admins currently exist (`NOT EXISTS (SELECT 1 FROM public.profiles WHERE role = 'admin')`), sets `role = 'admin'`, and inserts `admin.bootstrapped` into `admin_audit_logs`. Permanently self-locks afterward; invalid or repeat attempts fail without granting privileges.
4. `public.grant_admin_role(target_profile_id uuid, reason text)`: (`SECURITY DEFINER`, `SET search_path = pg_catalog, public`, `REVOKE ALL ... FROM PUBLIC`, `GRANT EXECUTE TO authenticated` gated internally by `public.is_admin()`). Audited procedure for existing verified admins to grant staff admin privileges.
5. `public.create_order_with_reservation(...)`:
   - Processes requested items sorted by `product_id` in one atomic transaction:
     1. Locks `products` row (`SELECT * FROM public.products WHERE id = $1 FOR UPDATE`)—same locking strategy shared by every stock-changing and reservation operation.
     2. Rechecks `status = 'active'` and `stock_quantity > 0`.
     3. Marks overdue `'held'` rows (`expires_at <= now()`) for that product as `'expired'` and ignores expired holds in availability sums.
     4. Aggregates `committed_held_qty = COALESCE(SUM(quantity), 0)` across active unexpired holds (`status = 'held' AND expires_at > now()`).
     5. Computes `remaining_stock = products.stock_quantity - committed_held_qty` and rejects (`409 Conflict`) if `requested_quantity > remaining_stock` (alongside `uq_one_active_hold_per_one_of_one` for one-of-one items).
     6. Validates explicit `notification_preference` (no default), valid E.164 `customer_whatsapp`, valid `customer_email` when `email_only` or `both`, and `returns_policy_acknowledged_at`.
     7. Inserts `orders` (`pending_whatsapp`), `order_items` (full listing snapshots), `inventory_reservations` (`status = 'held'`, `is_one_of_one`, `quantity`, `expires_at = created_at + 24h`) without decrementing `products.stock_quantity` (shifting `products.status = 'reserved'` only when `is_one_of_one = true`), and `order_access_tokens` (SHA-256 hash).
6. `public.create_custom_request(...)` & Contact-Validation Triggers: Locks `profiles` (`FOR UPDATE`), optionally stores supplied `whatsapp_number`/`email` on `profiles`, validates `notification_preference` (**no default**; `whatsapp_only` -> valid E.164 WhatsApp, `email_only` -> valid email, `both` -> both valid), enforces inches (`'in'`), and inserts `custom_requests` + attachments; backed by triggers on `custom_requests` (`BEFORE INSERT OR UPDATE`) and `profiles` (`BEFORE UPDATE`).
7. `public.update_product_stock(...)` (Admin Stock Adjustment): Locks `products` (`FOR UPDATE`), calculates active unexpired `'held'` sum, and rejects lowering physical `stock_quantity` below `committed_held_qty`.
8. `public.record_agreement_version(...)`: Admin-only atomic creation of `agreements`, sequential `agreement_versions` (`version_number = max + 1`), and `payment_schedule_items` (custom schedule sums equal `total_agreed_minor`; thrift orders require `'full_upfront'`). Rejects orders whose reservation is `'expired'` or `'cancelled'`. Marks any prior `'pending'` version as `'superseded'`, updates `agreements.current_version_id`, and logs to `communication_logs` + `admin_audit_logs`.
9. `public.confirm_agreement_version(...)`: Validates owner or non-revoked, non-expired `order_access_tokens`, rejects expired holds, confirms `current_version_id`, updates `orders.agreed_total_minor` / `status = 'agreement_confirmed'` or recalculates `custom_requests` balances (`outstanding_balance_minor`, `payment_verification_status`, transitioning `'in_production'` back to `'payment_pending'` if an amendment increases total above verified amount).
10. `public.verify_payment(...)`: Admin-only verification (`payments.status = 'verified'`, `verified_by_admin_id`, `verified_at`). For thrift orders, acquires `SELECT ... FOR UPDATE` on `products` first, rejects expired holds (`expires_at <= now()`), enforces **100% full agreed total within 24 hours**, transitions reservation `'held'` → `'converted'`, decrements physical `products.stock_quantity = products.stock_quantity - reservation.quantity` (avoiding double-counting), and transitions `products.status = 'sold'` when `stock_quantity = 0` (leaving `'active'` if remaining > 0). For custom fashion, updates `amount_verified_minor` / `outstanding_balance_minor` and unlocks `in_production` only at 100% (`'fully_verified'`).
11. `public.release_expired_reservations()`: Locks expired `'held'` reservations (`expires_at <= now()`) and parent `products` (`FOR UPDATE`), stamps `inventory_reservations.status = 'expired'`, `expired_at = now()`, `resolved_at = now()`, marks unpaid thrift orders (`pending_whatsapp` through `payment_pending`) and pending `agreements` as `'expired'`, returns one-of-one `products.status` to `'active'` without altering `stock_quantity` (since holds never decremented it), logs `reservation_expired` to `communication_logs`, and queues `notification_logs`.
12. `public.submit_thrift_return_request(...)` & `public.decide_thrift_return_request(...)`: Validates order ownership, same-order `order_item_id`, `COALESCE(delivered_at, collected_at)` + 24h deadline/`is_late_submission`, >=1 photo for exchanges & misdescribed-item claims, immutable original listing snapshot binding, and admin-only owner resolutions without auto-approvals or auto-reactivating returned thrift stock.
