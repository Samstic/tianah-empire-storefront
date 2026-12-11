# TIANAH EMPIRE — Phase 2, Step 4A: Database Migration Review & Implementation Plan (Version 3 — Full Security, Concurrency & SQL Verification Edition)

> **Document Status**: Phase 2, Step 4A Revised Technical Review (Supersedes V1 and V2; **Awaiting Explicit Owner Review & Approval**)  
> **Execution Status**: **PLANNING & DOCUMENTATION ONLY — ZERO MIGRATION FILES CREATED, ZERO SQL EXECUTED, ZERO SUPABASE CHANGES MADE**  
> **Source of Truth**: `TIANAH_EMPIRE_ARCHITECTURE.md`, `docs/architecture.md`, `docs/database-schema.md`, `docs/security-and-rls.md`, `docs/workflows-and-migrations.md`, and `docs/ai-coding-rules.md`  
> **Workspace Foundation Verified**: Next.js `16.5.1`, React `19.3.1`, TypeScript `5.8.3` (`strict: true`, `noUncheckedIndexedAccess: true`), Tailwind CSS `4.3.5`, Zod `4.6.7`, `@supabase/ssr` `0.12.7`, `@supabase/supabase-js` `2.120.0`, `server-only` `0.0.1`  
> **Current Database State**: Independently owned Supabase project verified read-only (`GET /auth/v1/settings` → `200 OK`). No `supabase/config.toml`, `supabase/migrations/`, `supabase/seed.sql`, `src/types/database.ts`, tables, RLS policies, triggers, functions, or Storage buckets exist yet.

---

## Mandatory Notice on Proposed SQL & Open Decisions

- Every SQL statement in this document is **PROPOSED SQL — NOT EXECUTED**. Nothing has been run against PostgreSQL or Supabase, and Step 4B is **not** approved automatically.
- Where owner choices remain open (specifically the **`pattern-deliverables` maximum upload size**, **merchant bank account configuration store**, **legal compliance review**, and **email/WhatsApp OTP providers**), placeholders such as `<OWNER_APPROVED_PATTERN_MAX_BYTES>` are used rather than assuming an unapproved decision.

---

## 0. Correction Register (Issues 1–10 Addressed from V2 → V3)

### Issue 1 — Redesign `prevent_role_escalation()` & Fix `current_user` Inside `SECURITY DEFINER`
- **Original Defect**: In V2, `prevent_role_escalation()`, `bootstrap_initial_admin()`, and `create_order_with_reservation()` were `SECURITY DEFINER` (owned by `postgres`) and checked `IF current_user NOT IN ('postgres', 'service_role')`. Inside a `SECURITY DEFINER` function, PostgreSQL sets `current_user` to the function owner (`postgres`), making that check unconditionally pass for any caller who reaches the function.
- **Exact Correction**:
  1. Redesign `public.prevent_role_escalation()` as **`SECURITY INVOKER`** (`SET search_path = pg_catalog, public`) so `current_user` accurately reflects the invoking PostgreSQL role (`authenticated`, `service_role`, or `postgres` when called via `bootstrap_initial_admin()` / `grant_admin_role()`).
  2. For all `SECURITY DEFINER` RPCs restricted to `service_role`, replace the flawed `current_user` check with a JWT-claim + `session_user` guard (`public.assert_service_role_or_dba()`, or inline `request.jwt.claim.role = 'service_role'` / `session_user IN ('postgres', 'supabase_admin')` when JWT claims are unset) paired with PostgreSQL `REVOKE ALL ... FROM PUBLIC, anon, authenticated; GRANT EXECUTE TO service_role;`.
- **Proposed SQL / Constraint**: See `public.prevent_role_escalation()` and `service_role` guard SQL in **Section 4.3** (`SECURITY INVOKER`, checking `current_user NOT IN ('postgres', 'supabase_admin', 'service_role') AND NOT public.is_admin()`).
- **Security Implications**: Eliminates silent bypass of the trigger guard if RLS is misconfigured or bypassed; blocks authenticated self-promotion at both RLS `WITH CHECK` and `BEFORE UPDATE` trigger layers while allowing `bootstrap_initial_admin()` (`postgres`) and `grant_admin_role()` (`public.is_admin()`) to promote roles cleanly.
- **How It Will Be Tested**: Direct `authenticated` `UPDATE public.profiles SET role = 'admin'` via PostgREST and SQL `SET LOCAL ROLE authenticated` must fail with `42501`; `service_role` and `grant_admin_role()` executed by an existing admin succeed.

### Issue 2 — Fully Implement Return-Evidence Synchronization & Deferred Validation
- **Original Defect**: V2 commented out `CREATE CONSTRAINT TRIGGER trg_verify_return_evidence_commit`, omitted a cross-order match constraint guaranteeing `thrift_return_evidence.order_id = thrift_return_requests.order_id`, and omitted the SQL body of `submit_thrift_return_request(...)`.
- **Exact Correction**:
  1. Add `UNIQUE (id, order_id)` on `thrift_return_requests` and enforce composite FK `FOREIGN KEY (return_request_id, order_id) REFERENCES public.thrift_return_requests(id, order_id) ON DELETE CASCADE` on `thrift_return_evidence`.
  2. Activate `CREATE TRIGGER trg_sync_return_evidence_count` (`AFTER INSERT OR DELETE ON public.thrift_return_evidence`) and `CREATE CONSTRAINT TRIGGER trg_verify_return_evidence_commit` (`AFTER INSERT OR UPDATE ON public.thrift_return_requests DEFERRABLE INITIALLY DEFERRED`).
  3. Provide the complete SQL body of `submit_thrift_return_request(...)` atomically inserting `thrift_return_requests` (with initial `evidence_count`) and `thrift_return_evidence` rows in one transaction.
- **Proposed SQL / Constraint**: Composite FK `(return_request_id, order_id)`, active `CREATE TRIGGER` / `CREATE CONSTRAINT TRIGGER`, and full `submit_thrift_return_request(...)` SQL in **Sections 1.3.18–19 and 4.3**.
- **Security Implications**: Prevents cross-order evidence attachment, blocks spoofing `evidence_count >= 1` without real `thrift_return_evidence` records, and prevents deleting the sole photo from an active exchange or misdescribed-item claim.
- **How It Will Be Tested**: Exchange/misdescribed requests with 0 photos fail (`23514`); mismatched `order_id` on `thrift_return_evidence` fails (`23503`); inserting a request with `evidence_count = 1` and zero child rows fails on `COMMIT` (`23514`); deleting the only evidence row fails (`23514`); valid atomic submission with 2 photos commits with `evidence_count = 2`.

### Issue 3 — Complete SQL Bodies & Explicit Permissions for Every Listed Function & Trigger
- **Original Defect**: V2 listed 26 functions in a table but omitted 15 full function SQL bodies and several `CREATE TRIGGER` attachments.
- **Exact Correction**: Accounted for **all 30 functions** (14 trigger functions + 16 helper/RPC functions) with **complete, unabbreviated PostgreSQL SQL bodies**, active `CREATE TRIGGER` statements, pinned `SET search_path`, and explicit `REVOKE ALL` / `GRANT EXECUTE` statements in **Section 4**.
- **Proposed SQL / Constraint**: Full Section 4.1–4.4 SQL inventory with zero omitted bodies.
- **Security Implications**: Eliminates unreviewed `SECURITY DEFINER` gaps, mutable `search_path` hijack risks, and default `PUBLIC` PostgREST RPC exposure.
- **How It Will Be Tested**: Static PostgreSQL catalog verification (`pg_proc` `prosecdef`, `proconfig` containing `search_path`, and `has_function_privilege('anon', ...)` / `has_function_privilege('authenticated', ...)` checks) after Step 4B migration push.

### Issue 4 — Prevent More Than One Verified Full Payment Per Thrift Order & Prove Idempotent `verify_payment()`
- **Original Defect**: V2 lacked a uniqueness guard preventing two `'verified'` payment rows on the same thrift order and omitted the SQL body of `verify_payment()`.
- **Exact Correction**:
  1. Add partial unique index `uq_payments_one_verified_per_thrift_order ON public.payments (order_id) WHERE order_id IS NOT NULL AND status = 'verified'`.
  2. Provide complete `verify_payment(...)` SQL locking in canonical deadlock-free order (`orders`/`custom_requests` → `products ORDER BY id` → `inventory_reservations` → `payments`), returning idempotently if `v_payment.status = 'verified'`, rejecting expired thrift holds (`expires_at <= now()`), and decrementing `products.stock_quantity` strictly once when transitioning `'held'` → `'converted'`.
- **Proposed SQL / Constraint**: `uq_payments_one_verified_per_thrift_order` + complete `verify_payment(...)` body in **Sections 1.3.16 and 4.3**.
- **Security Implications**: Guarantees physical `products.stock_quantity` can never be double-decremented via concurrent or duplicate verification requests and blocks duplicate verified payments on thrift orders.
- **How It Will Be Tested**: Calling `verify_payment()` twice concurrently or sequentially on the same payment decrements `stock_quantity` exactly once; attempting to verify a second full payment for the same thrift `order_id` fails with `23505`.

### Issue 5 — Enforce `agreements.current_version_id` Belongs to the Same Agreement
- **Original Defect**: Single-column FK `current_version_id REFERENCES public.agreement_versions(id)` allowed `agreements` row `A` to point to an `agreement_versions` row belonging to agreement `B`.
- **Exact Correction**: Add `UNIQUE (id, agreement_id)` on `public.agreement_versions` and replace the single-column FK on `public.agreements` with composite `FOREIGN KEY (current_version_id, id) REFERENCES public.agreement_versions(id, agreement_id) DEFERRABLE INITIALLY DEFERRED` (using PostgreSQL `MATCH SIMPLE`, which allows `current_version_id IS NULL` initially and strictly enforces `(current_version_id, id)` match once populated).
- **Proposed SQL / Constraint**: `UNIQUE (id, agreement_id)` + `fk_agreements_current_version_same_agreement` in **Section 1.3.13–14 & 1.4**.
- **Security Implications**: Prevents cross-customer or cross-order quote/pricing substitution at the foreign-key layer.
- **How It Will Be Tested**: Attempting to set `agreements(id = A).current_version_id` to a version whose `agreement_id = B` fails at commit with `23503`.

### Issue 6 — Enforce Ownership & Parent Consistency for Measurements, Custom Requests, Return Evidence & Deliveries
- **Original Defect**: `custom_requests.saved_measurement_id` lacked an ownership check against `customer_id`; `custom_request_attachments` lacked path-prefix and uploader checks; `thrift_return_requests` lacked a trigger verifying `original_product_id` and `customer_id` against `order_items`/`orders`; `deliveries` lacked parent/confirmed-agreement/path-prefix verification.
- **Exact Correction**:
  1. Added `validate_custom_request_integrity()` verifying `customer_measurements.customer_id = NEW.customer_id` when `saved_measurement_id IS NOT NULL` (preserving `ON DELETE SET NULL`).
  2. Added `validate_custom_attachment_ownership()` verifying `custom-requests/<customer_id>/<custom_request_id>/%` path prefix and owner/admin uploader.
  3. Added composite FK `(return_request_id, order_id)` on `thrift_return_evidence` + `validate_thrift_return_integrity()` verifying `orders.customer_id`, `order_items.product_id`, `deliveries` receipt timestamps, and `validate_thrift_return_evidence_integrity()` checking `orders/<order_id>/returns/%`.
  4. Expanded `validate_delivery_integrity()` checking `agreement_version_id` belongs to the exact `order_id`/`custom_request_id` and is `'confirmed'`, checking `deliverable` method/path prefixes, verifying `updated_by_admin_id` role, and enforcing 100% payment gates.
- **Proposed SQL / Constraint**: Complete SQL bodies and trigger attachments in **Section 4.3**.
- **Security Implications**: Closes cross-tenant reference spoofing (`saved_measurement_id`), cross-order storage path binding, and unconfirmed-agreement delivery bypasses.
- **How It Will Be Tested**: Negative tests passing another customer's `saved_measurement_id`, another order's `order_item_id`/`agreement_version_id`, or mismatched storage path prefixes must fail with `23503`/`23514`/`42501`.

### Issue 7 — Atomic Multi-Item Order Reservation Expiry
- **Original Defect**: V2's just-in-time expired-hold sweep inside `create_order_with_reservation()` only expired the single `inventory_reservations` row for the currently locked product, leaving sibling line items on a multi-item expired order in `'held'` while the parent `orders` row became `'expired'`.
- **Exact Correction**: In both `create_order_with_reservation()` and `release_expired_reservations()`:
  1. Discover every expired hold (`status = 'held' AND expires_at <= v_now`) touching the target products (or all expired holds for cron), collect the full set of `v_expired_order_ids`, and lock the **union of requested `product_id`s and all sibling `product_id`s** of `v_expired_order_ids` in a **single ascending `ORDER BY id ASC` `FOR UPDATE` query** on `public.products`!
  2. Update **every** `'held'` row `WHERE order_id = ANY(v_expired_order_ids)` → `'expired'`, mark all unpaid parent `orders` and pending `agreements` `'expired'`, restore **every** touched one-of-one `products.status = 'active'` where no active hold remains, and log `reservation_expired` + `notification_logs`.
- **Proposed SQL / Constraint**: Complete `create_order_with_reservation(...)` and `release_expired_reservations()` in **Section 4.3**.
- **Security Implications**: Prevents half-expired multi-item orders, stuck `'reserved'` sibling thrift items, and AB/BA multi-product lock deadlocks.
- **How It Will Be Tested**: Multi-item order `(P1, P2)` expires (`expires_at <= now()`); a new order requests `P2` before Cron runs → both `P1` and `P2` reservations atomically transition to `'expired'`, `O1` becomes `'expired'`, `P1` and `P2` become `'active'`, and `O2` succeeds.

### Issue 8 — Comprehensive Caller Auth, Ownership, Concurrency & Privilege Audit of Every Function
- **Original Defect**: Some V2 RPCs lacked SQL bodies proving how `auth.uid()`, `is_admin()`, row locks, and `REVOKE`/`GRANT` were enforced.
- **Exact Correction**: Audited every one of the 14 trigger functions and 16 helper/RPC functions in **Section 4.1–4.3** with explicit caller checks, row-lock ordering, `SET search_path`, and `REVOKE ALL` / minimal `GRANT EXECUTE`.
- **Proposed SQL / Constraint**: Section 4.1 privilege matrix + Section 4.3 complete SQL definitions.
- **Security Implications**: Zero unauthenticated or cross-customer RPC bypasses; zero privilege escalation vectors.
- **How It Will Be Tested**: Verification Matrix negative tests (Section 8) verifying every `service_role`-only RPC rejects `anon` and `authenticated`, and every admin RPC rejects regular customers (`42501`).

### Issue 9 — Complete 22-Table RLS, Grants, Storage Authorization, Composite FKs & Approved Phase 1 Rules Audit
- **Original Defect**: Needed full parity across all 22 tables, non-assumed open decisions, and verified alignment with Phase 1 business rules.
- **Exact Correction**: Verified all 22 tables' DDL, composite FKs, table `REVOKE`/`GRANT` baseline, split `anon`/`authenticated` catalog RLS, Storage signed-URL authorization matrix (with `pattern-deliverables` max size left as `<OWNER_APPROVED_PATTERN_MAX_BYTES>`), and all Phase 1 business rules.
- **Proposed SQL / Constraint**: Full 22-table SQL in **Section 2.2** and bucket SQL in **Section 3.3**.
- **Security Implications**: Defense-in-depth across SQL role privileges, RLS policies, triggers, and server-signed private buckets.
- **How It Will Be Tested**: Role-matrix verification across `anon`, `customer`, `admin`, and `service_role` in **Section 8**.

### Issue 10 — Add Full Verification Matrix
- **Original Defect**: V2 lacked a structured verification matrix with positive, negative security, concurrency tests, and expected PostgreSQL/HTTP errors.
- **Exact Correction**: Added **Section 8: Comprehensive Verification Matrix** covering positive, negative security, concurrent transaction tests, and exact PostgreSQL `SQLSTATE` + API HTTP error expectations across every workflow.
- **Proposed SQL / Constraint**: Verification test suite specifications in **Section 8**.
- **Security Implications**: Converts architectural guarantees into repeatable pre-merge acceptance checks for Phases 2–6.
- **How It Will Be Tested**: Executed via Supabase local/staging test harness (`pgTAP` / Vitest + Supabase client roles) in Step 4B / Phase 6.

---

## 1. Complete Proposed Database Schema (`public` Schema — 22 Tables)

### 1.1 Global Conventions
- **Schema**: `public` in TIANAH EMPIRE's independently owned Supabase PostgreSQL database.
- **Primary Keys**: `uuid DEFAULT gen_random_uuid()`.
- **Currency (NGN Only)**: Integer minor units (**kobo**, `*_minor integer`) + `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`.
- **Measurements (Inches Only)**: `measurement_unit text NOT NULL DEFAULT 'in' CHECK (measurement_unit = 'in')`.
- **Format Regexes**: E.164 WhatsApp `^\+[1-9][0-9]{7,14}$`; Email `^[^@\s]+@[^@\s]+\.[^@\s]+$`.

### 1.2 Entity-Relationship Summary

```text
auth.users ──(1:1)──▶ profiles ──(1:N)──▶ customer_measurements (inches; UNIQUE (id, customer_id))
                         │
                         ├──(0..1:N)──▶ orders (guest-capable thrift)
                         │                ├──(1:N)──▶ order_items (UNIQUE (id, order_id)) ──(N:1 RESTRICT)──▶ products ◀── categories
                         │                ├──(1:N)──▶ inventory_reservations (24h fixed hold)                └── product_images
                         │                ├──(1:N)──▶ order_access_tokens (SHA-256; zero client RLS)
                         │                ├──(1:N)──▶ order_recovery_challenges (OTP; zero client RLS)
                         │                ├──(1:N RESTRICT)──▶ thrift_return_requests (UNIQUE (id, order_id)) ──(1:N)──▶ thrift_return_evidence
                         │                └──(1:0..1)──▶ agreements*
                         │
                         └──(1:N RESTRICT)──▶ custom_requests (registration mandatory)
                                                  ├──(1:N CASCADE)──▶ custom_request_attachments
                                                  └──(1:0..1)──▶ agreements*

*Exclusive Parent Arc (order_id XOR custom_request_id):
  agreements ──(composite DEFERRABLE FK (current_version_id, id))──▶ agreement_versions (UNIQUE (id, agreement_id))
    └──▶ payment_schedule_items (UNIQUE (id, agreement_version_id))
  payments   (composite FK to schedule_items; uq_payments_one_verified_per_thrift_order)
  deliveries (trigger checks parent agreement_version + 100% payment gate)
  communication_logs (append-only) | notification_logs | admin_audit_logs (append-only)
```

### 1.3 Complete Table-by-Table Schema Definitions (All 22 Tables)

1. **`profiles`**: `id uuid PK REFERENCES auth.users(id) ON DELETE CASCADE`, `full_name text NOT NULL`, `email text NULL CHECK (... ~* email)`, `phone text NULL`, `whatsapp_number text NULL CHECK (... ~ E.164)`, `notification_preference text NULL CHECK (... IN ('whatsapp_only','email_only','both'))` *(no default)*, `role text NOT NULL DEFAULT 'customer' CHECK (... IN ('customer','admin'))`, `created_at`, `updated_at`. Index: `idx_profiles_role (role)`. *(No `FORCE ROW LEVEL SECURITY`.)*
2. **`customer_measurements`**: `id uuid PK`, `customer_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE`, `label text NOT NULL DEFAULT 'Primary'`, `measurement_unit text NOT NULL DEFAULT 'in' CHECK (measurement_unit = 'in')`, `measurements_in jsonb NOT NULL CHECK (jsonb_typeof(measurements_in) = 'object' AND measurements_in <> '{}'::jsonb)`, `created_at`, `updated_at`. Unique: `UNIQUE (id, customer_id)`. Index: `idx_customer_measurements_customer (customer_id)`.
3. **`categories`**: `id uuid PK`, `name text NOT NULL`, `slug text NOT NULL UNIQUE`, `description text NULL`, `sort_order integer NOT NULL DEFAULT 0`, `is_active boolean NOT NULL DEFAULT true`, `created_at`. Index: `idx_categories_active_sort (is_active, sort_order)`.
4. **`products`**: `id uuid PK`, `category_id uuid NULL REFERENCES public.categories(id) ON DELETE SET NULL`, `title text NOT NULL`, `slug text NOT NULL UNIQUE`, `description text NOT NULL`, `product_type text NOT NULL CHECK (product_type IN ('thrift','ready_to_wear'))`, `condition_grade text NULL CHECK (... IN ('new_with_tags','mint','gently_used','vintage_fair'))`, `size_label text NOT NULL`, `garment_measurements_in jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(garment_measurements_in) = 'object')`, `listed_price_minor integer NOT NULL CHECK (listed_price_minor > 0)`, `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`, `is_one_of_one boolean NOT NULL DEFAULT true`, `stock_quantity integer NOT NULL DEFAULT 1 CHECK (stock_quantity >= 0)`, `status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','active','reserved','sold','archived'))`, `published_at timestamptz NULL`, `created_at`, `updated_at`. Constraints: `CHECK (product_type <> 'thrift' OR condition_grade IS NOT NULL)`, `CHECK (NOT is_one_of_one OR stock_quantity <= 1)`. Indexes: `idx_products_active_catalog (category_id, created_at DESC) WHERE status = 'active'`, `idx_products_status (status, updated_at DESC)`.
5. **`product_images`**: `id uuid PK`, `product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE CASCADE`, `storage_path text NOT NULL`, `alt_text text NULL`, `sort_order integer NOT NULL DEFAULT 0`, `is_primary boolean NOT NULL DEFAULT false`, `created_at`. Indexes: `UNIQUE uq_product_primary_image (product_id) WHERE is_primary = true`, `idx_product_images_product (product_id, sort_order)`.
6. **`orders`**: `id uuid PK`, `order_number text NOT NULL UNIQUE`, `customer_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`, `customer_name text NOT NULL`, `customer_email text NULL CHECK (...)`, `customer_whatsapp text NOT NULL CHECK (... ~ E.164)`, `notification_preference text NOT NULL CHECK (... IN ('whatsapp_only','email_only','both'))` *(no default)*, `requested_fulfilment_preference text NOT NULL DEFAULT 'delivery' CHECK (... IN ('delivery','pickup'))`, `delivery_address jsonb NULL CHECK (delivery_address IS NULL OR jsonb_typeof(delivery_address) = 'object')`, `listed_subtotal_minor integer NOT NULL CHECK (listed_subtotal_minor > 0)`, `agreed_total_minor integer NULL CHECK (agreed_total_minor IS NULL OR agreed_total_minor >= 0)`, `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`, `reservation_expires_at timestamptz NOT NULL CHECK (reservation_expires_at = created_at + interval '24 hours')`, `expired_at timestamptz NULL`, `status text NOT NULL DEFAULT 'pending_whatsapp' CHECK (status IN ('pending_whatsapp','negotiating','agreement_pending','agreement_confirmed','payment_pending','payment_verified','in_fulfilment','dispatched','ready_for_pickup','completed','expired','cancelled'))`, `whatsapp_handoff_at timestamptz NULL`, `returns_policy_acknowledged_at timestamptz NOT NULL`, `customer_notes text NULL`, `admin_notes text NULL`, `created_at`, `updated_at`. Constraints: `CHECK (status <> 'expired' OR expired_at IS NOT NULL)`, `CHECK (notification_preference NOT IN ('email_only','both') OR (customer_email IS NOT NULL AND customer_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'))`. Indexes: `idx_orders_customer (customer_id, created_at DESC)`, `idx_orders_status (status, reservation_expires_at)`.
7. **`order_items`**: `id uuid PK`, `order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE`, `product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT`, `product_slug_snapshot text NOT NULL`, `product_title_snapshot text NOT NULL`, `description_snapshot text NOT NULL`, `condition_grade_snapshot text NULL`, `size_label_snapshot text NOT NULL`, `garment_measurements_in_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(garment_measurements_in_snapshot) = 'object')`, `primary_image_path_snapshot text NULL`, `listed_unit_price_minor_snapshot integer NOT NULL CHECK (> 0)`, `quantity integer NOT NULL CHECK (> 0)`, `listed_line_total_minor integer NOT NULL CHECK (listed_line_total_minor = listed_unit_price_minor_snapshot * quantity)`. Unique: `UNIQUE (order_id, product_id)`, `UNIQUE (id, order_id)`.
8. **`inventory_reservations`**: `id uuid PK`, `order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE`, `product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE CASCADE`, `is_one_of_one boolean NOT NULL`, `quantity integer NOT NULL CHECK (quantity > 0)`, `status text NOT NULL DEFAULT 'held' CHECK (status IN ('held','converted','released','expired'))`, `expires_at timestamptz NOT NULL CHECK (expires_at = created_at + interval '24 hours')`, `expired_at timestamptz NULL`, `expiry_notified_at timestamptz NULL`, `resolved_at timestamptz NULL`, `created_at`. Constraints: `UNIQUE (order_id, product_id)`, `CHECK (NOT is_one_of_one OR quantity = 1)`, `CHECK (status <> 'expired' OR (expired_at IS NOT NULL AND resolved_at IS NOT NULL))`. Indexes: `UNIQUE uq_one_active_hold_per_one_of_one (product_id) WHERE status = 'held' AND is_one_of_one = true`, `idx_reservations_product_held_active (product_id, expires_at) INCLUDE (quantity) WHERE status = 'held'`, `idx_reservations_held_expiry (expires_at) WHERE status = 'held'`, `idx_reservations_order (order_id)`.
9. **`order_access_tokens`**: `id uuid PK`, `order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE`, `token_hash text NOT NULL UNIQUE`, `scope text NOT NULL DEFAULT 'order_portal' CHECK (scope IN ('order_portal','agreement_review'))`, `expires_at timestamptz NOT NULL`, `revoked_at timestamptz NULL`, `last_used_at timestamptz NULL`, `created_at`. Index: `idx_order_access_tokens_order (order_id, scope)`.
10. **`order_recovery_challenges`**: `id uuid PK`, `order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE`, `whatsapp_number_hash text NOT NULL`, `otp_hash text NOT NULL`, `attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0 AND attempt_count <= 5)`, `expires_at timestamptz NOT NULL`, `consumed_at timestamptz NULL`, `created_at`. Index: `idx_order_recovery_order (order_id, created_at DESC)`.
11. **`custom_requests`**: `id uuid PK`, `request_number text NOT NULL UNIQUE`, `customer_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT`, `saved_measurement_id uuid NULL REFERENCES public.customer_measurements(id) ON DELETE SET NULL`, `notification_preference text NOT NULL CHECK (notification_preference IN ('whatsapp_only','email_only','both'))` *(no default)*, `service_type text NOT NULL CHECK (service_type IN ('custom_dressmaking','pattern_drafting'))`, `deliverable_type text NOT NULL CHECK (deliverable_type IN ('physical_garment','digital_pattern','physical_pattern','digital_and_physical_pattern'))`, `garment_type text NOT NULL`, `style_notes text NOT NULL`, `fabric_notes text NULL`, `measurement_unit text NOT NULL DEFAULT 'in' CHECK (measurement_unit = 'in')`, `measurements_in jsonb NOT NULL CHECK (jsonb_typeof(measurements_in) = 'object' AND measurements_in <> '{}'::jsonb)`, `desired_date date NULL`, `agreed_total_minor integer NULL CHECK (agreed_total_minor IS NULL OR agreed_total_minor >= 0)`, `amount_verified_minor integer NOT NULL DEFAULT 0 CHECK (amount_verified_minor >= 0)`, `outstanding_balance_minor integer NOT NULL DEFAULT 0 CHECK (outstanding_balance_minor >= 0)`, `payment_verification_status text NOT NULL DEFAULT 'unpaid' CHECK (payment_verification_status IN ('unpaid','partially_verified','fully_verified'))`, `next_payment_deadline date NULL`, `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`, `status text NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted','negotiating','agreement_pending','agreement_confirmed','payment_pending','in_production','fitting_ready','ready_for_delivery','completed','declined','cancelled'))`, `admin_notes text NULL`, `created_at`, `updated_at`. Constraints: service/deliverable checks + **100% verified production gate** `CHECK (status NOT IN ('in_production','fitting_ready','ready_for_delivery','completed') OR (agreed_total_minor IS NOT NULL AND amount_verified_minor >= agreed_total_minor AND outstanding_balance_minor = 0 AND payment_verification_status = 'fully_verified'))`. Indexes: `idx_custom_requests_customer (customer_id, created_at DESC)`, `idx_custom_requests_status (status, created_at DESC)`.
12. **`custom_request_attachments`**: `id uuid PK`, `custom_request_id uuid NOT NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE`, `storage_path text NOT NULL UNIQUE`, `file_type text NOT NULL CHECK (file_type IN ('image/jpeg','image/png','image/webp'))`, `file_size_bytes integer NOT NULL CHECK (file_size_bytes > 0)`, `uploaded_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT`, `created_at`. Index: `idx_custom_request_attachments_req (custom_request_id)`.
13. **`agreements`**: `id uuid PK`, `order_id uuid NULL UNIQUE REFERENCES public.orders(id) ON DELETE CASCADE`, `custom_request_id uuid NULL UNIQUE REFERENCES public.custom_requests(id) ON DELETE CASCADE`, `current_version_id uuid NULL`, `status text NOT NULL DEFAULT 'pending_customer_confirmation' CHECK (status IN ('pending_customer_confirmation','confirmed','declined','superseded','expired','cancelled'))`, `created_at`, `updated_at`. Constraints: XOR parent `CHECK`, plus **composite DEFERRABLE FK** `FOREIGN KEY (current_version_id, id) REFERENCES public.agreement_versions (id, agreement_id) DEFERRABLE INITIALLY DEFERRED`.
14. **`agreement_versions`**: `id uuid PK`, `agreement_id uuid NOT NULL REFERENCES public.agreements(id) ON DELETE CASCADE`, `version_number integer NOT NULL CHECK (version_number >= 1)`, `quote_kind text NOT NULL CHECK (quote_kind IN ('original','revised','amendment'))`, `base_price_minor integer NOT NULL CHECK (>= 0)`, `additional_charges_minor integer NOT NULL DEFAULT 0 CHECK (>= 0)`, `amendment_fee_minor integer NOT NULL DEFAULT 0 CHECK (>= 0)`, `delivery_fee_minor integer NOT NULL DEFAULT 0 CHECK (>= 0)`, `total_agreed_minor integer NOT NULL CHECK (total_agreed_minor = base_price_minor + additional_charges_minor + amendment_fee_minor + delivery_fee_minor)`, `payment_arrangement text NOT NULL DEFAULT 'full_upfront' CHECK (payment_arrangement IN ('full_upfront','deposit_and_balance','instalments'))`, `payment_deadline date NULL`, `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`, `fulfilment_method text NOT NULL CHECK (fulfilment_method IN ('delivery','pickup','digital_delivery','digital_and_physical'))`, `expected_fulfilment_date date NOT NULL`, `agreed_terms_summary text NOT NULL`, `revision_reason text NULL`, `charge_breakdown jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(charge_breakdown) = 'array')`, `created_by_admin_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT`, `created_at`, `customer_decision text NOT NULL DEFAULT 'pending' CHECK (customer_decision IN ('pending','confirmed','declined','superseded'))`, `confirmed_by_customer_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`, `confirmed_via text NULL CHECK (confirmed_via IS NULL OR confirmed_via IN ('authenticated_portal','secure_guest_link'))`, `customer_decided_at timestamptz NULL`, `customer_decision_note text NULL`. Unique: `UNIQUE (agreement_id, version_number)`, **`UNIQUE (id, agreement_id)`**. Constraint: `CHECK (version_number = 1 OR revision_reason IS NOT NULL)`.
15. **`payment_schedule_items`**: `id uuid PK`, `agreement_version_id uuid NOT NULL REFERENCES public.agreement_versions(id) ON DELETE CASCADE`, `installment_number integer NOT NULL CHECK (installment_number >= 1)`, `label text NOT NULL`, `amount_minor integer NOT NULL CHECK (amount_minor > 0)`, `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`, `due_date date NOT NULL`, `created_at`. Unique: `UNIQUE (agreement_version_id, installment_number)`, `UNIQUE (id, agreement_version_id)`. Index: `idx_payment_schedule_version (agreement_version_id, due_date)`.
16. **`payments`**: `id uuid PK`, `order_id uuid NULL REFERENCES public.orders(id) ON DELETE CASCADE`, `custom_request_id uuid NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE`, `agreement_version_id uuid NOT NULL REFERENCES public.agreement_versions(id) ON DELETE RESTRICT`, `payment_schedule_item_id uuid NULL`, `payment_type text NOT NULL CHECK (payment_type IN ('full','deposit','instalment','balance','amendment_extra'))`, `method text NOT NULL DEFAULT 'bank_transfer' CHECK (method IN ('bank_transfer','manual_studio_prepayment'))`, `amount_minor integer NOT NULL CHECK (amount_minor > 0)`, `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`, `status text NOT NULL DEFAULT 'claimed' CHECK (status IN ('claimed','proof_submitted','verified','rejected','refunded'))`, `customer_claim_reference text NULL`, `proof_storage_path text NULL`, `recorded_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`, `verified_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`, `verified_at timestamptz NULL`, `verification_note text NULL`, `created_at`, `updated_at`. Constraints: XOR parent `CHECK`, `CHECK (order_id IS NULL OR payment_type = 'full')`, `CHECK (status <> 'verified' OR (verified_by_admin_id IS NOT NULL AND verified_at IS NOT NULL))`, composite FK `(payment_schedule_item_id, agreement_version_id) REFERENCES public.payment_schedule_items(id, agreement_version_id)`. Indexes: **`UNIQUE uq_payments_one_verified_per_thrift_order ON public.payments (order_id) WHERE order_id IS NOT NULL AND status = 'verified'`**, `UNIQUE uq_payments_verified_schedule_item ON public.payments (payment_schedule_item_id) WHERE status = 'verified' AND payment_schedule_item_id IS NOT NULL`, `idx_payments_order (order_id, created_at DESC)`, `idx_payments_custom (custom_request_id, created_at DESC)`.
17. **`deliveries`**: `id uuid PK`, `order_id uuid NULL REFERENCES public.orders(id) ON DELETE CASCADE`, `custom_request_id uuid NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE`, `agreement_version_id uuid NOT NULL REFERENCES public.agreement_versions(id) ON DELETE RESTRICT`, `fulfilment_method text NOT NULL CHECK (fulfilment_method IN ('delivery','pickup','digital_delivery','digital_and_physical'))`, `status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','preparing','ready_for_pickup','dispatched','digital_delivered','delivered','collected','failed'))`, `courier_name text NULL`, `tracking_reference text NULL`, `digital_asset_storage_path text NULL`, `dispatched_at timestamptz NULL`, `delivered_at timestamptz NULL`, `collected_at timestamptz NULL`, `updated_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`, `created_at`, `updated_at`. Constraints: XOR parent `CHECK`, `CHECK (status <> 'delivered' OR delivered_at IS NOT NULL)`, `CHECK (status <> 'collected' OR collected_at IS NOT NULL)`. Indexes: `idx_deliveries_order (order_id)`, `idx_deliveries_custom (custom_request_id)`.
18. **`thrift_return_requests`**: `id uuid PK`, `request_number text NOT NULL UNIQUE`, `order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE RESTRICT`, `order_item_id uuid NULL`, `original_product_id uuid NULL REFERENCES public.products(id) ON DELETE RESTRICT`, `original_listing_snapshot jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(original_listing_snapshot) = 'object')`, `customer_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`, `customer_name text NOT NULL`, `customer_whatsapp text NOT NULL CHECK (... ~ E.164)`, `claim_category text NOT NULL CHECK (claim_category IN ('change_of_mind','general_exchange','significantly_different_from_description'))`, `request_type text NOT NULL CHECK (request_type IN ('return','exchange','refund_exception','misdescribed_item'))`, `requested_resolution text NULL CHECK (requested_resolution IS NULL OR requested_resolution IN ('exchange','refund','owner_determination'))`, `customer_reason text NOT NULL`, `delivered_or_collected_at timestamptz NOT NULL`, `exchange_deadline_at timestamptz NOT NULL CHECK (exchange_deadline_at = delivered_or_collected_at + interval '24 hours')`, `submitted_within_24h boolean NOT NULL`, `is_late_submission boolean NOT NULL DEFAULT false CHECK (is_late_submission = NOT submitted_within_24h)`, `evidence_count integer NOT NULL DEFAULT 0 CHECK (evidence_count >= 0)`, `status text NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted','under_review','approved_exchange','approved_refund_exception','approved_misdescribed_exchange','approved_misdescribed_refund','declined','completed_externally','cancelled'))`, `returned_item_condition_notes text NULL`, `exchange_replacement_product_id uuid NULL REFERENCES public.products(id) ON DELETE SET NULL`, `decision_reason text NULL`, `approved_amount_minor integer NULL CHECK (approved_amount_minor IS NULL OR approved_amount_minor > 0)`, `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`, `decided_by_admin_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`, `decided_at timestamptz NULL`, `completed_externally_at timestamptz NULL`, `external_handling_note text NULL`, `created_at`, `updated_at`. Unique: **`UNIQUE (id, order_id)`**. Composite FK: `FOREIGN KEY (order_item_id, order_id) REFERENCES public.order_items(id, order_id)`. Remaining `CHECK`s: `order_item_id NOT NULL` for exchanges/misdescribed items, `evidence_count >= 1` for exchanges/misdescribed items, admin decision/reason/amount rules. Indexes: `idx_thrift_returns_order (order_id, created_at DESC)`, `idx_thrift_returns_status (claim_category, status, is_late_submission, created_at DESC)`.
19. **`thrift_return_evidence`**: `id uuid PK`, `return_request_id uuid NOT NULL`, `order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE RESTRICT`, `storage_path text NOT NULL UNIQUE`, `mime_type text NOT NULL CHECK (mime_type IN ('image/jpeg','image/png','image/webp'))`, `file_size_bytes integer NOT NULL CHECK (file_size_bytes > 0)`, `uploaded_by_profile_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`, `created_at`. Composite FK: **`FOREIGN KEY (return_request_id, order_id) REFERENCES public.thrift_return_requests(id, order_id) ON DELETE CASCADE`**. Indexes: `idx_return_evidence_request (return_request_id)`, `idx_return_evidence_order (order_id)`.
20. **`communication_logs`**: `id uuid PK`, `order_id uuid NULL REFERENCES public.orders(id) ON DELETE CASCADE`, `custom_request_id uuid NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE`, `channel text NOT NULL CHECK (channel IN ('whatsapp','website_portal','internal_note'))`, `event_type text NOT NULL`, `summary text NOT NULL`, `actor_profile_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`, `created_at`. XOR parent `CHECK`. Indexes: `idx_comm_logs_order (order_id, created_at DESC)`, `idx_comm_logs_custom (custom_request_id, created_at DESC)`.
21. **`notification_logs`**: `id uuid PK`, `order_id uuid NULL REFERENCES public.orders(id) ON DELETE CASCADE`, `custom_request_id uuid NULL REFERENCES public.custom_requests(id) ON DELETE CASCADE`, `profile_id uuid NULL REFERENCES public.profiles(id) ON DELETE SET NULL`, `channel text NOT NULL CHECK (channel IN ('whatsapp','email'))`, `event_type text NOT NULL`, `attempt_status text NOT NULL CHECK (attempt_status IN ('queued','sent_to_provider','failed','skipped_no_provider'))`, `provider_name text NULL`, `provider_message_id text NULL`, `error_message text NULL`, `attempted_at timestamptz NOT NULL DEFAULT now()`. Constraint: `CHECK (num_nonnulls(order_id, custom_request_id) <= 1 AND num_nonnulls(order_id, custom_request_id, profile_id) >= 1)`. Indexes: `idx_notification_logs_order`, `idx_notification_logs_custom`, `idx_notification_logs_profile`.
22. **`admin_audit_logs`**: `id uuid PK`, `actor_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT`, `action text NOT NULL`, `entity_type text NOT NULL`, `entity_id uuid NOT NULL`, `changes jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(changes) = 'object')`, `created_at`. Indexes: `idx_admin_audit_entity (entity_type, entity_id, created_at DESC)`, `idx_admin_audit_actor (actor_id, created_at DESC)`.

### 1.4 Critical Proposed Constraint DDL

```sql
-- PROPOSED SQL — NOT EXECUTED

-- Same-agreement current_version_id enforcement (DEFERRABLE composite FK)
ALTER TABLE public.agreement_versions
  ADD CONSTRAINT uq_agreement_versions_id_agreement
  UNIQUE (id, agreement_id);

ALTER TABLE public.agreements
  ADD CONSTRAINT fk_agreements_current_version_same_agreement
  FOREIGN KEY (current_version_id, id)
  REFERENCES public.agreement_versions (id, agreement_id)
  DEFERRABLE INITIALLY DEFERRED;

-- Single verified full payment per thrift order
CREATE UNIQUE INDEX uq_payments_one_verified_per_thrift_order
  ON public.payments (order_id)
  WHERE order_id IS NOT NULL AND status = 'verified';

-- Single verified payment per custom schedule milestone
CREATE UNIQUE INDEX uq_payments_verified_schedule_item
  ON public.payments (payment_schedule_item_id)
  WHERE status = 'verified' AND payment_schedule_item_id IS NOT NULL;

-- Same-order return evidence composite FK
ALTER TABLE public.thrift_return_requests
  ADD CONSTRAINT uq_thrift_returns_id_order
  UNIQUE (id, order_id);

ALTER TABLE public.thrift_return_evidence
  ADD CONSTRAINT fk_return_evidence_same_order
  FOREIGN KEY (return_request_id, order_id)
  REFERENCES public.thrift_return_requests (id, order_id)
  ON DELETE CASCADE;
```

---

## 2. Complete Executable RLS Policies for All 22 Tables

```sql
-- PROPOSED SQL — NOT EXECUTED

-- 1. Schema & Default-Deny Table Privileges
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON SEQUENCES FROM PUBLIC, anon, authenticated;

REVOKE ALL ON
  public.profiles, public.customer_measurements, public.categories, public.products,
  public.product_images, public.orders, public.order_items, public.inventory_reservations,
  public.order_access_tokens, public.order_recovery_challenges, public.custom_requests,
  public.custom_request_attachments, public.agreements, public.agreement_versions,
  public.payment_schedule_items, public.payments, public.deliveries,
  public.thrift_return_requests, public.thrift_return_evidence, public.communication_logs,
  public.notification_logs, public.admin_audit_logs
FROM PUBLIC, anon, authenticated;

GRANT ALL ON ALL TABLES IN SCHEMA public TO service_role;

-- Minimal anon grants (catalog browsing only)
GRANT SELECT ON public.categories, public.products, public.product_images TO anon;

-- Minimal authenticated grants (all restricted further by RLS)
GRANT SELECT, INSERT, UPDATE ON public.profiles TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.customer_measurements TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.categories, public.products, public.product_images TO authenticated;
GRANT SELECT, UPDATE ON public.orders TO authenticated;
GRANT SELECT ON public.order_items, public.inventory_reservations TO authenticated;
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
-- ZERO grants to anon/authenticated on order_access_tokens & order_recovery_challenges

-- 2. Enable RLS on All 22 Tables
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

-- 3. Non-Recursive Role Helpers (must be created before policies)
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
    SELECT 1 FROM public.profiles p
    WHERE p.id = v_uid AND p.role = 'admin'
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

-- 4. Table-by-Table Policies (All 22 Tables)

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

-- [3] categories (anon policy never calls is_admin())
CREATE POLICY categories_select_anon ON public.categories FOR SELECT TO anon
  USING (is_active = true);
CREATE POLICY categories_select_authenticated ON public.categories FOR SELECT TO authenticated
  USING (is_active = true OR public.is_admin());
CREATE POLICY categories_admin_insert ON public.categories FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());
CREATE POLICY categories_admin_update ON public.categories FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());
CREATE POLICY categories_admin_delete ON public.categories FOR DELETE TO authenticated
  USING (public.is_admin());

-- [4] products (anon policy never calls is_admin())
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

-- [5] product_images (anon policy never calls is_admin())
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

-- [6] orders (guest access via service_role; customer pref via update_notification_preference)
CREATE POLICY orders_select_owner_or_admin ON public.orders FOR SELECT TO authenticated
  USING (customer_id = auth.uid() OR public.is_admin());
CREATE POLICY orders_admin_update ON public.orders FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

-- [7] order_items
CREATE POLICY order_items_select_owner_or_admin ON public.order_items FOR SELECT TO authenticated
  USING (public.is_admin() OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = order_items.order_id AND o.customer_id = auth.uid()));

-- [8] inventory_reservations
CREATE POLICY inventory_reservations_select_admin ON public.inventory_reservations FOR SELECT TO authenticated
  USING (public.is_admin());

-- [9] order_access_tokens -> DEFAULT DENY (0 client policies + 0 client privileges)
-- [10] order_recovery_challenges -> DEFAULT DENY (0 client policies + 0 client privileges)

-- [11] custom_requests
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

-- [12] custom_request_attachments
CREATE POLICY custom_attachments_select_owner_or_admin ON public.custom_request_attachments FOR SELECT TO authenticated
  USING (public.is_admin() OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = custom_request_attachments.custom_request_id AND cr.customer_id = auth.uid()));
CREATE POLICY custom_attachments_insert_owner ON public.custom_request_attachments FOR INSERT TO authenticated
  WITH CHECK (uploaded_by = auth.uid() AND EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = custom_request_attachments.custom_request_id AND cr.customer_id = auth.uid()));
CREATE POLICY custom_attachments_admin_delete ON public.custom_request_attachments FOR DELETE TO authenticated
  USING (public.is_admin());

-- [13] agreements
CREATE POLICY agreements_select_owner_or_admin ON public.agreements FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = agreements.order_id AND o.customer_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = agreements.custom_request_id AND cr.customer_id = auth.uid())
  );
CREATE POLICY agreements_admin_insert ON public.agreements FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());
CREATE POLICY agreements_admin_update ON public.agreements FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

-- [14] agreement_versions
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
CREATE POLICY agreement_versions_admin_insert ON public.agreement_versions FOR INSERT TO authenticated
  WITH CHECK (public.is_admin() AND created_by_admin_id = auth.uid());

-- [15] payment_schedule_items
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
CREATE POLICY schedule_items_admin_insert ON public.payment_schedule_items FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());

-- [16] payments (claims via submit_payment_claim() service_role; admin direct/verify)
CREATE POLICY payments_select_owner_or_admin ON public.payments FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = payments.order_id AND o.customer_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = payments.custom_request_id AND cr.customer_id = auth.uid())
  );
CREATE POLICY payments_admin_insert ON public.payments FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());
CREATE POLICY payments_admin_update ON public.payments FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

-- [17] deliveries
CREATE POLICY deliveries_select_owner_or_admin ON public.deliveries FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = deliveries.order_id AND o.customer_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = deliveries.custom_request_id AND cr.customer_id = auth.uid())
  );
CREATE POLICY deliveries_admin_insert ON public.deliveries FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());
CREATE POLICY deliveries_admin_update ON public.deliveries FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

-- [18] thrift_return_requests
CREATE POLICY returns_select_owner_or_admin ON public.thrift_return_requests FOR SELECT TO authenticated
  USING (public.is_admin() OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = thrift_return_requests.order_id AND o.customer_id = auth.uid()));
CREATE POLICY returns_admin_update ON public.thrift_return_requests FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

-- [19] thrift_return_evidence
CREATE POLICY return_evidence_select_owner_or_admin ON public.thrift_return_evidence FOR SELECT TO authenticated
  USING (public.is_admin() OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = thrift_return_evidence.order_id AND o.customer_id = auth.uid()));
CREATE POLICY return_evidence_admin_delete ON public.thrift_return_evidence FOR DELETE TO authenticated
  USING (public.is_admin());

-- [20] communication_logs
CREATE POLICY comm_logs_select_owner_or_admin ON public.communication_logs FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR (
      channel <> 'internal_note'
      AND (
        EXISTS (SELECT 1 FROM public.orders o WHERE o.id = communication_logs.order_id AND o.customer_id = auth.uid())
        OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = communication_logs.custom_request_id AND cr.customer_id = auth.uid())
      )
    )
  );
CREATE POLICY comm_logs_admin_insert ON public.communication_logs FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());

-- [21] notification_logs
CREATE POLICY notification_logs_select_owner_or_admin ON public.notification_logs FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR profile_id = auth.uid()
    OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = notification_logs.order_id AND o.customer_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.custom_requests cr WHERE cr.id = notification_logs.custom_request_id AND cr.customer_id = auth.uid())
  );

-- [22] admin_audit_logs
CREATE POLICY admin_audit_logs_select_admin ON public.admin_audit_logs FOR SELECT TO authenticated
  USING (public.is_admin());
```

---

## 3. Storage Security & Signed-URL Authorization

| Bucket | Visibility | Size Limit | Allowed MIME Types | Canonical Object Path | Policy Model |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`product-media`** | Public | `5242880` (5 MB) | `image/jpeg`, `image/png`, `image/webp` | `products/<product_id>/<uuid>.<ext>` | Public `SELECT`; `public.is_admin()` write/delete |
| **`custom-references`** | Private | `5242880` (5 MB) | `image/jpeg`, `image/png`, `image/webp` | `custom-requests/<customer_id>/<custom_request_id>/<uuid>.<ext>` | Zero `anon`/`authenticated` `storage.objects` policies; `POST /api/uploads/sign` (`service_role`) only |
| **`payment-proofs`** | Private | `5242880` (5 MB) | `image/jpeg`, `image/png`, `image/webp`, `application/pdf` | `orders/<order_id>/payments/<uuid>.<ext>` or `custom-requests/<custom_request_id>/payments/<uuid>.<ext>` | Zero `anon`/`authenticated` `storage.objects` policies; `POST /api/uploads/sign` (`service_role`) only |
| **`return-evidence`** | Private | `5242880` (5 MB) | `image/jpeg`, `image/png`, `image/webp` | `orders/<order_id>/returns/<uuid>.<ext>` | Zero `anon`/`authenticated` `storage.objects` policies; `POST /api/uploads/sign` (`service_role`) only |
| **`pattern-deliverables`** | Private | **`<OWNER_APPROVED_PATTERN_MAX_BYTES>`** *(open decision)* | `application/pdf`, `image/png`, `image/jpeg`, `application/zip` | `custom-requests/<customer_id>/<custom_request_id>/deliverables/<uuid>.<ext>` | Zero `anon`/`authenticated` `storage.objects` policies; admin upload only; signed read URLs for owner after 100% payment & delivery |

```sql
-- PROPOSED SQL — NOT EXECUTED (pattern-deliverables file_size_limit awaits owner decision)
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES
  ('product-media', 'product-media', true, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
  ('custom-references', 'custom-references', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
  ('payment-proofs', 'payment-proofs', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf']),
  ('return-evidence', 'return-evidence', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
  ('pattern-deliverables', 'pattern-deliverables', false, NULL /* <OWNER_APPROVED_PATTERN_MAX_BYTES> */, ARRAY['application/pdf', 'image/png', 'image/jpeg', 'application/zip'])
ON CONFLICT (id) DO NOTHING;

CREATE POLICY product_media_public_read ON storage.objects FOR SELECT TO public
  USING (bucket_id = 'product-media');
CREATE POLICY product_media_admin_insert ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'product-media' AND public.is_admin());
CREATE POLICY product_media_admin_update ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'product-media' AND public.is_admin())
  WITH CHECK (bucket_id = 'product-media' AND public.is_admin());
CREATE POLICY product_media_admin_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'product-media' AND public.is_admin());
```

---

## 4. Complete Database Functions, Triggers & Atomic RPCs (All 30 Functions Accounted For)

### 4.1 Complete Function Inventory (14 Trigger Functions + 16 Helper/RPC Functions)

- **Trigger Functions (14)**: `set_updated_at`, `handle_new_user`, `prevent_role_escalation`, `validate_profile_contact_guard`, `validate_custom_request_integrity`, `validate_custom_attachment_ownership`, `lock_inventory_reservation_lifecycle`, `enforce_agreement_version_immutability`, `enforce_payment_schedule_immutability`, `validate_payment_integrity`, `validate_delivery_integrity`, `validate_thrift_return_integrity`, `sync_thrift_return_evidence_count`, `verify_return_evidence_on_commit`. *(All 14 have `SET search_path` pinned and `EXECUTE` revoked from `PUBLIC, anon, authenticated`.)*
- **Helpers & Atomic RPCs (16)**: `is_admin`, `get_my_profile_role`, `get_public_product_availability`, `bootstrap_initial_admin`, `grant_admin_role`, `create_order_with_reservation`, `create_custom_request`, `update_product_stock`, `record_agreement_version`, `confirm_agreement_version`, `submit_payment_claim`, `verify_payment`, `release_expired_reservations`, `submit_thrift_return_request`, `decide_thrift_return_request`, `update_notification_preference`.
- **Note on `is_admin()` & `get_my_profile_role()`**: Complete SQL bodies and `REVOKE`/`GRANT` statements appear in **Section 2**. The remaining **28 complete SQL bodies**, trigger attachments, and permissions follow in full below.

### 4.2 Complete SQL Bodies — Trigger Functions & Attachments

```sql
-- PROPOSED SQL — NOT EXECUTED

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

-- [T3] prevent_role_escalation() -- SECURITY INVOKER so current_user is real caller!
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

-- [T4] validate_profile_contact_guard()
CREATE OR REPLACE FUNCTION public.validate_profile_contact_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_needs_whatsapp boolean := false;
  v_needs_email boolean := false;
BEGIN
  IF NEW.notification_preference IN ('whatsapp_only', 'both') THEN
    v_needs_whatsapp := true;
  END IF;
  IF NEW.notification_preference IN ('email_only', 'both') THEN
    v_needs_email := true;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.custom_requests cr
    WHERE cr.customer_id = NEW.id
      AND cr.status NOT IN ('completed', 'declined', 'cancelled')
      AND cr.notification_preference IN ('whatsapp_only', 'both')
  ) THEN
    v_needs_whatsapp := true;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.custom_requests cr
    WHERE cr.customer_id = NEW.id
      AND cr.status NOT IN ('completed', 'declined', 'cancelled')
      AND cr.notification_preference IN ('email_only', 'both')
  ) THEN
    v_needs_email := true;
  END IF;

  IF v_needs_whatsapp AND (NEW.whatsapp_number IS NULL OR NEW.whatsapp_number !~ '^\+[1-9][0-9]{7,14}$') THEN
    RAISE EXCEPTION 'Cannot clear or invalidate WhatsApp number while preference or active custom requests require it.'
      USING ERRCODE = '23514';
  END IF;

  IF v_needs_email AND (NEW.email IS NULL OR NEW.email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$') THEN
    RAISE EXCEPTION 'Cannot clear or invalidate email while preference or active custom requests require it.'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.validate_profile_contact_guard() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER trg_profiles_contact_guard
  BEFORE UPDATE OF email, whatsapp_number, notification_preference ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.validate_profile_contact_guard();

-- [T5] validate_custom_request_integrity() (contact channels + saved_measurement ownership)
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
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer profile % not found.', NEW.customer_id USING ERRCODE = '23503';
  END IF;

  IF NEW.notification_preference IN ('whatsapp_only', 'both')
     AND (v_profile.whatsapp_number IS NULL OR v_profile.whatsapp_number !~ '^\+[1-9][0-9]{7,14}$') THEN
    RAISE EXCEPTION 'Valid E.164 WhatsApp number required on profile for % preference.', NEW.notification_preference
      USING ERRCODE = '23514';
  END IF;

  IF NEW.notification_preference IN ('email_only', 'both')
     AND (v_profile.email IS NULL OR v_profile.email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$') THEN
    RAISE EXCEPTION 'Valid email address required on profile for % preference.', NEW.notification_preference
      USING ERRCODE = '23514';
  END IF;

  IF NEW.saved_measurement_id IS NOT NULL THEN
    SELECT cm.customer_id INTO v_meas_owner
    FROM public.customer_measurements cm
    WHERE cm.id = NEW.saved_measurement_id;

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

-- [T6] validate_custom_attachment_ownership()
CREATE OR REPLACE FUNCTION public.validate_custom_attachment_ownership()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_customer_id uuid;
  v_uploader_role text;
BEGIN
  SELECT cr.customer_id INTO v_customer_id
  FROM public.custom_requests cr
  WHERE cr.id = NEW.custom_request_id;

  IF v_customer_id IS NULL THEN
    RAISE EXCEPTION 'Custom request not found.' USING ERRCODE = '23503';
  END IF;

  IF NEW.storage_path ~ '\.\.'
     OR NEW.storage_path NOT LIKE ('custom-requests/' || v_customer_id::text || '/' || NEW.custom_request_id::text || '/%') THEN
    RAISE EXCEPTION 'Invalid custom-references storage path.' USING ERRCODE = '22023';
  END IF;

  IF NEW.uploaded_by IS DISTINCT FROM v_customer_id THEN
    SELECT p.role INTO v_uploader_role FROM public.profiles p WHERE p.id = NEW.uploaded_by;
    IF v_uploader_role IS DISTINCT FROM 'admin' THEN
      RAISE EXCEPTION 'Attachment uploader must be request owner or admin.' USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.validate_custom_attachment_ownership() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER trg_custom_attachments_ownership
  BEFORE INSERT OR UPDATE ON public.custom_request_attachments
  FOR EACH ROW EXECUTE FUNCTION public.validate_custom_attachment_ownership();

-- [T7] lock_inventory_reservation_lifecycle()
CREATE OR REPLACE FUNCTION public.lock_inventory_reservation_lifecycle()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NEW.expires_at IS DISTINCT FROM OLD.expires_at
     OR NEW.created_at IS DISTINCT FROM OLD.created_at
     OR NEW.is_one_of_one IS DISTINCT FROM OLD.is_one_of_one
     OR NEW.quantity IS DISTINCT FROM OLD.quantity
     OR NEW.order_id IS DISTINCT FROM OLD.order_id
     OR NEW.product_id IS DISTINCT FROM OLD.product_id THEN
    RAISE EXCEPTION 'Reservation deadline, product, order, and quantity are immutable.' USING ERRCODE = '23514';
  END IF;

  IF OLD.status IN ('expired', 'released', 'converted') AND NEW.status IS DISTINCT FROM OLD.status THEN
    RAISE EXCEPTION 'Terminal reservation status (%) cannot transition to %.', OLD.status, NEW.status
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.lock_inventory_reservation_lifecycle() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER trg_inventory_reservations_lock
  BEFORE UPDATE ON public.inventory_reservations
  FOR EACH ROW EXECUTE FUNCTION public.lock_inventory_reservation_lifecycle();

-- [T8] enforce_agreement_version_immutability()
CREATE OR REPLACE FUNCTION public.enforce_agreement_version_immutability()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'agreement_versions rows are append-only and cannot be deleted.' USING ERRCODE = '42501';
  END IF;

  IF OLD.customer_decision <> 'pending' THEN
    RAISE EXCEPTION 'Confirmed, declined, or superseded agreement versions are frozen.' USING ERRCODE = '42501';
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
    RAISE EXCEPTION 'Agreement terms and pricing fields are immutable; append a new version.' USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.enforce_agreement_version_immutability() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER trg_agreement_versions_immutable
  BEFORE UPDATE OR DELETE ON public.agreement_versions
  FOR EACH ROW EXECUTE FUNCTION public.enforce_agreement_version_immutability();

-- [T9] enforce_payment_schedule_immutability()
CREATE OR REPLACE FUNCTION public.enforce_payment_schedule_immutability()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
BEGIN
  RAISE EXCEPTION 'payment_schedule_items rows are immutable.' USING ERRCODE = '42501';
END;
$$;
REVOKE ALL ON FUNCTION public.enforce_payment_schedule_immutability() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER trg_payment_schedule_immutable
  BEFORE UPDATE OR DELETE ON public.payment_schedule_items
  FOR EACH ROW EXECUTE FUNCTION public.enforce_payment_schedule_immutability();

-- [T10] validate_payment_integrity()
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
  SELECT * INTO v_version FROM public.agreement_versions WHERE id = NEW.agreement_version_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Referenced agreement_version does not exist.' USING ERRCODE = '23503';
  END IF;

  IF v_version.customer_decision <> 'confirmed' THEN
    RAISE EXCEPTION 'Payments must reference a customer-confirmed agreement version.' USING ERRCODE = '23514';
  END IF;

  SELECT * INTO v_agreement FROM public.agreements WHERE id = v_version.agreement_id;

  IF NEW.order_id IS NOT NULL THEN
    IF v_agreement.order_id IS DISTINCT FROM NEW.order_id THEN
      RAISE EXCEPTION 'agreement_version_id does not belong to order_id.' USING ERRCODE = '23514';
    END IF;

    SELECT * INTO v_order FROM public.orders WHERE id = NEW.order_id;
    IF v_order.status IN ('pending_whatsapp', 'negotiating', 'agreement_pending', 'expired', 'cancelled')
       OR v_order.reservation_expires_at <= pg_catalog.now() THEN
      RAISE EXCEPTION 'Thrift order is unconfirmed, cancelled, or expired.' USING ERRCODE = 'P0001';
    END IF;

    IF NEW.payment_type <> 'full' OR NEW.amount_minor <> v_version.total_agreed_minor THEN
      RAISE EXCEPTION 'Thrift orders require 100%% full agreed payment.' USING ERRCODE = '23514';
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
      RAISE EXCEPTION 'Custom request is not in an active payable state.' USING ERRCODE = 'P0001';
    END IF;

    IF NEW.proof_storage_path IS NOT NULL
       AND (NEW.proof_storage_path ~ '\.\.' OR NEW.proof_storage_path NOT LIKE ('custom-requests/' || NEW.custom_request_id::text || '/payments/%')) THEN
      RAISE EXCEPTION 'Invalid payment-proofs path for custom request.' USING ERRCODE = '22023';
    END IF;
  END IF;

  IF NEW.status = 'verified' THEN
    SELECT p.role INTO v_verifier_role FROM public.profiles p WHERE p.id = NEW.verified_by_admin_id;
    IF v_verifier_role IS DISTINCT FROM 'admin' THEN
      RAISE EXCEPTION 'Only an authorized admin may verify payments.' USING ERRCODE = '42501';
    END IF;
  END IF;

  IF TG_OP = 'UPDATE' AND OLD.status = 'verified' THEN
    IF NEW.order_id IS DISTINCT FROM OLD.order_id
       OR NEW.custom_request_id IS DISTINCT FROM OLD.custom_request_id
       OR NEW.agreement_version_id IS DISTINCT FROM OLD.agreement_version_id
       OR NEW.amount_minor IS DISTINCT FROM OLD.amount_minor
       OR NEW.payment_type IS DISTINCT FROM OLD.payment_type
       OR NEW.verified_by_admin_id IS DISTINCT FROM OLD.verified_by_admin_id THEN
      RAISE EXCEPTION 'Verified payment ledger amounts and parent bindings are immutable.' USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.validate_payment_integrity() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER trg_payments_integrity
  BEFORE INSERT OR UPDATE ON public.payments
  FOR EACH ROW EXECUTE FUNCTION public.validate_payment_integrity();

-- [T11] validate_delivery_integrity() (parent agreement + path prefix + 100% payment gate)
CREATE OR REPLACE FUNCTION public.validate_delivery_integrity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_version public.agreement_versions%ROWTYPE;
  v_agreement public.agreements%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
  v_admin_role text;
BEGIN
  IF NEW.updated_by_admin_id IS NOT NULL THEN
    SELECT p.role INTO v_admin_role FROM public.profiles p WHERE p.id = NEW.updated_by_admin_id;
    IF v_admin_role IS DISTINCT FROM 'admin' THEN
      RAISE EXCEPTION 'Deliveries may only be updated by an authorized admin.' USING ERRCODE = '42501';
    END IF;
  END IF;

  SELECT * INTO v_version FROM public.agreement_versions WHERE id = NEW.agreement_version_id;
  IF NOT FOUND OR v_version.customer_decision <> 'confirmed' THEN
    RAISE EXCEPTION 'Deliveries require a customer-confirmed agreement version.' USING ERRCODE = '23514';
  END IF;

  SELECT * INTO v_agreement FROM public.agreements WHERE id = v_version.agreement_id;

  IF NEW.order_id IS NOT NULL THEN
    IF v_agreement.order_id IS DISTINCT FROM NEW.order_id THEN
      RAISE EXCEPTION 'agreement_version_id does not belong to order_id.' USING ERRCODE = '23514';
    END IF;
    IF NEW.digital_asset_storage_path IS NOT NULL THEN
      RAISE EXCEPTION 'Thrift orders cannot attach digital pattern deliverables.' USING ERRCODE = '23514';
    END IF;
    IF NEW.status IN ('ready_for_pickup', 'dispatched', 'delivered', 'collected') THEN
      SELECT * INTO v_order FROM public.orders WHERE id = NEW.order_id;
      IF NOT EXISTS (
        SELECT 1 FROM public.payments pay
        WHERE pay.order_id = NEW.order_id
          AND pay.status = 'verified'
          AND pay.amount_minor >= v_order.agreed_total_minor
      ) THEN
        RAISE EXCEPTION 'Thrift pickup/dispatch blocked until 100%% of agreed total is verified.' USING ERRCODE = 'P0001';
      END IF;
    END IF;
  ELSE
    IF v_agreement.custom_request_id IS DISTINCT FROM NEW.custom_request_id THEN
      RAISE EXCEPTION 'agreement_version_id does not belong to custom_request_id.' USING ERRCODE = '23514';
    END IF;
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = NEW.custom_request_id;
    IF NEW.digital_asset_storage_path IS NOT NULL
       AND (NEW.digital_asset_storage_path ~ '\.\.'
            OR NEW.digital_asset_storage_path NOT LIKE ('custom-requests/' || v_custom.customer_id::text || '/' || NEW.custom_request_id::text || '/deliverables/%')) THEN
      RAISE EXCEPTION 'Invalid pattern-deliverables storage path.' USING ERRCODE = '22023';
    END IF;
    IF NEW.status IN ('preparing', 'ready_for_pickup', 'dispatched', 'digital_delivered', 'delivered', 'collected') THEN
      IF v_custom.payment_verification_status <> 'fully_verified' OR v_custom.outstanding_balance_minor <> 0 THEN
        RAISE EXCEPTION 'Custom request fulfilment blocked until 100%% of agreed total is verified.' USING ERRCODE = 'P0001';
      END IF;
    END IF;
  END IF;

  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.validate_delivery_integrity() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER trg_deliveries_integrity
  BEFORE INSERT OR UPDATE ON public.deliveries
  FOR EACH ROW EXECUTE FUNCTION public.validate_delivery_integrity();

-- [T12] validate_thrift_return_integrity() (parent product, customer, evidence path checks)
CREATE OR REPLACE FUNCTION public.validate_thrift_return_integrity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_order public.orders%ROWTYPE;
  v_item public.order_items%ROWTYPE;
BEGIN
  SELECT * INTO v_order FROM public.orders WHERE id = NEW.order_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found.' USING ERRCODE = '23503';
  END IF;

  IF v_order.customer_id IS NOT NULL AND NEW.customer_id IS NOT NULL AND NEW.customer_id IS DISTINCT FROM v_order.customer_id THEN
    RAISE EXCEPTION 'Return customer_id does not match order customer_id.' USING ERRCODE = '42501';
  END IF;

  IF NEW.order_item_id IS NOT NULL THEN
    SELECT * INTO v_item FROM public.order_items WHERE id = NEW.order_item_id AND order_id = NEW.order_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'order_item_id does not belong to order_id.' USING ERRCODE = '23503';
    END IF;
    IF NEW.original_product_id IS DISTINCT FROM v_item.product_id THEN
      RAISE EXCEPTION 'original_product_id must match order_items.product_id.' USING ERRCODE = '23514';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.validate_thrift_return_integrity() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER trg_thrift_returns_integrity
  BEFORE INSERT OR UPDATE ON public.thrift_return_requests
  FOR EACH ROW EXECUTE FUNCTION public.validate_thrift_return_integrity();

-- [T13] sync_thrift_return_evidence_count() & [T14] verify_return_evidence_on_commit()
CREATE OR REPLACE FUNCTION public.sync_thrift_return_evidence_count()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_req_id uuid := COALESCE(NEW.return_request_id, OLD.return_request_id);
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.storage_path ~ '\.\.'
       OR NEW.storage_path NOT LIKE ('orders/' || NEW.order_id::text || '/returns/%') THEN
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
    RAISE EXCEPTION 'Return evidence_count (%) does not match actual evidence rows (%).',
      NEW.evidence_count, v_actual_count
      USING ERRCODE = '23514';
  END IF;

  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.sync_thrift_return_evidence_count() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.verify_return_evidence_on_commit() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER trg_sync_return_evidence_count
  AFTER INSERT OR DELETE ON public.thrift_return_evidence
  FOR EACH ROW EXECUTE FUNCTION public.sync_thrift_return_evidence_count();

CREATE CONSTRAINT TRIGGER trg_verify_return_evidence_commit
  AFTER INSERT OR UPDATE ON public.thrift_return_requests
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.verify_return_evidence_on_commit();

-- Attach set_updated_at() triggers across all mutable updated_at tables:
CREATE TRIGGER trg_profiles_updated_at BEFORE UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_measurements_updated_at BEFORE UPDATE ON public.customer_measurements FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_products_updated_at BEFORE UPDATE ON public.products FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_orders_updated_at BEFORE UPDATE ON public.orders FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_custom_requests_updated_at BEFORE UPDATE ON public.custom_requests FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_agreements_updated_at BEFORE UPDATE ON public.agreements FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_payments_updated_at BEFORE UPDATE ON public.payments FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_deliveries_updated_at BEFORE UPDATE ON public.deliveries FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE TRIGGER trg_returns_updated_at BEFORE UPDATE ON public.thrift_return_requests FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
```

### 4.3 Complete SQL Bodies — Remaining 14 Helper & Atomic RPC Functions (`is_admin` & `get_my_profile_role` in Section 2)

```sql
-- PROPOSED SQL — NOT EXECUTED

-- [R3] get_public_product_availability(uuid[])
CREATE OR REPLACE FUNCTION public.get_public_product_availability(p_product_ids uuid[])
RETURNS TABLE (product_id uuid, remaining_stock integer, effective_status text)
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

-- [R4] bootstrap_initial_admin() (service_role ONLY, one-time forever)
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
    RAISE EXCEPTION 'Initial administrator bootstrap has already completed.' USING ERRCODE = '42501';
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
    RAISE EXCEPTION 'Verified initial admin account not found or email unconfirmed.' USING ERRCODE = 'P0002';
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
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_actor_id uuid := auth.uid();
  v_target public.profiles%ROWTYPE;
BEGIN
  IF v_actor_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an existing verified administrator may grant admin roles.' USING ERRCODE = '42501';
  END IF;
  IF pg_catalog.btrim(COALESCE(p_reason, '')) = '' THEN
    RAISE EXCEPTION 'Audit reason is required.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_target FROM public.profiles WHERE id = p_target_profile_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Target profile not found.' USING ERRCODE = 'P0002';
  END IF;

  IF v_target.role <> 'admin' THEN
    UPDATE public.profiles SET role = 'admin', updated_at = pg_catalog.now() WHERE id = p_target_profile_id;
    INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
    VALUES (
      v_actor_id, 'admin.role_granted', 'profiles', p_target_profile_id,
      pg_catalog.jsonb_build_object('from_role', v_target.role, 'to_role', 'admin', 'reason', p_reason)
    );
  END IF;

  RETURN p_target_profile_id;
END;
$$;
REVOKE ALL ON FUNCTION public.grant_admin_role(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.grant_admin_role(uuid, text) TO authenticated, service_role;

-- [R6] create_order_with_reservation(...) -- Atomic multi-item expired-order sweep + FOR UPDATE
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
  v_requested_pids uuid[];
  v_expired_order_ids uuid[];
  v_all_lock_pids uuid[];
  v_pid uuid;
  v_item record;
  v_product public.products%ROWTYPE;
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

  IF p_items IS NULL OR pg_catalog.jsonb_typeof(p_items) <> 'array' OR pg_catalog.jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'At least one order item is required.' USING ERRCODE = '22023';
  END IF;

  SELECT ARRAY(
    SELECT DISTINCT (elem ->> 'product_id')::uuid
    FROM pg_catalog.jsonb_array_elements(p_items) AS elem
  ) INTO v_requested_pids;

  -- Discover any expired holds touching requested products + ALL sibling products of those expired orders
  SELECT ARRAY(
    SELECT DISTINCT r.order_id
    FROM public.inventory_reservations r
    WHERE r.product_id = ANY(v_requested_pids)
      AND r.status = 'held'
      AND r.expires_at <= v_now
  ) INTO v_expired_order_ids;

  SELECT ARRAY(
    SELECT DISTINCT pid
    FROM (
      SELECT unnest(v_requested_pids) AS pid
      UNION
      SELECT r.product_id AS pid
      FROM public.inventory_reservations r
      WHERE v_expired_order_ids IS NOT NULL
        AND r.order_id = ANY(v_expired_order_ids)
        AND r.status = 'held'
    ) all_pids
    ORDER BY pid ASC
  ) INTO v_all_lock_pids;

  -- Acquire single deterministic FOR UPDATE lock pass on ALL involved products (deadlock-free)
  FOREACH v_pid IN ARRAY v_all_lock_pids LOOP
    PERFORM 1 FROM public.products WHERE id = v_pid FOR UPDATE;
  END LOOP;

  -- Atomically expire ALL reservations/orders/agreements belonging to any expired multi-item order
  IF v_expired_order_ids IS NOT NULL AND pg_catalog.array_length(v_expired_order_ids, 1) > 0 THEN
    FOR v_exp_order IN
      SELECT * FROM public.orders WHERE id = ANY(v_expired_order_ids) FOR UPDATE
    LOOP
      UPDATE public.inventory_reservations
      SET status = 'expired', expired_at = v_now, resolved_at = v_now, expiry_notified_at = v_now
      WHERE order_id = v_exp_order.id AND status = 'held';

      IF v_exp_order.status IN ('pending_whatsapp', 'negotiating', 'agreement_pending', 'agreement_confirmed', 'payment_pending') THEN
        UPDATE public.orders
        SET status = 'expired', expired_at = v_now, updated_at = v_now
        WHERE id = v_exp_order.id;

        UPDATE public.agreements
        SET status = 'expired', updated_at = v_now
        WHERE order_id = v_exp_order.id AND status = 'pending_customer_confirmation';

        INSERT INTO public.communication_logs (order_id, channel, event_type, summary)
        VALUES (v_exp_order.id, 'website_portal', 'reservation_expired', '24-hour reservation window expired automatically.');

        INSERT INTO public.notification_logs (order_id, profile_id, channel, event_type, attempt_status)
        SELECT v_exp_order.id, v_exp_order.customer_id, ch, 'reservation_expired', 'queued'
        FROM unnest(
          CASE v_exp_order.notification_preference
            WHEN 'both' THEN ARRAY['whatsapp', 'email']
            WHEN 'email_only' THEN ARRAY['email']
            ELSE ARRAY['whatsapp']
          END
        ) AS ch;
      END IF;
    END LOOP;

    UPDATE public.products p
    SET status = 'active', updated_at = v_now
    WHERE p.id = ANY(v_all_lock_pids)
      AND p.is_one_of_one = true
      AND p.status = 'reserved'
      AND p.stock_quantity > 0
      AND NOT EXISTS (
        SELECT 1 FROM public.inventory_reservations r
        WHERE r.product_id = p.id AND r.status = 'held' AND r.expires_at > v_now
      );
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

  FOR v_item IN
    SELECT (elem ->> 'product_id')::uuid AS product_id, SUM((elem ->> 'quantity')::integer)::integer AS quantity
    FROM pg_catalog.jsonb_array_elements(p_items) AS elem
    GROUP BY (elem ->> 'product_id')::uuid
    ORDER BY (elem ->> 'product_id')::uuid ASC
  LOOP
    SELECT * INTO v_product FROM public.products WHERE id = v_item.product_id;
    IF NOT FOUND OR v_product.status <> 'active' OR v_product.stock_quantity <= 0 THEN
      RAISE EXCEPTION 'Product % is unavailable.', v_item.product_id USING ERRCODE = 'P0001';
    END IF;

    SELECT COALESCE(pg_catalog.sum(r.quantity), 0)::integer INTO v_held_qty
    FROM public.inventory_reservations r
    WHERE r.product_id = v_product.id AND r.status = 'held' AND r.expires_at > v_now;

    v_remaining := v_product.stock_quantity - v_held_qty;
    IF v_item.quantity <= 0 OR v_item.quantity > v_remaining THEN
      RAISE EXCEPTION 'Insufficient remaining stock for product %.', v_product.id USING ERRCODE = 'P0001';
    END IF;

    SELECT pi.storage_path INTO v_primary_image
    FROM public.product_images pi WHERE pi.product_id = v_product.id AND pi.is_primary = true LIMIT 1;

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

  RETURN v_order_id;
END;
$$;
REVOKE ALL ON FUNCTION public.create_order_with_reservation(
  uuid, text, text, text, text, text, jsonb, text, timestamptz, text, text, jsonb
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_order_with_reservation(
  uuid, text, text, text, text, text, jsonb, text, timestamptz, text, text, jsonb
) TO service_role;

-- [R7] create_custom_request(...)
CREATE OR REPLACE FUNCTION public.create_custom_request(
  p_request_number text,
  p_saved_measurement_id uuid,
  p_notification_preference text,
  p_whatsapp_number text,
  p_email text,
  p_service_type text,
  p_deliverable_type text,
  p_garment_type text,
  p_style_notes text,
  p_fabric_notes text,
  p_measurements_in jsonb,
  p_desired_date date,
  p_attachments jsonb DEFAULT '[]'::jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_customer_id uuid := auth.uid();
  v_req_id uuid := gen_random_uuid();
  v_profile public.profiles%ROWTYPE;
  v_att record;
BEGIN
  IF v_customer_id IS NULL THEN
    RAISE EXCEPTION 'Authentication is required for custom requests.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_profile FROM public.profiles WHERE id = v_customer_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Customer profile not found.' USING ERRCODE = 'P0002';
  END IF;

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
      SELECT
        (elem ->> 'storage_path') AS storage_path,
        (elem ->> 'file_type') AS file_type,
        (elem ->> 'file_size_bytes')::integer AS file_size_bytes
      FROM pg_catalog.jsonb_array_elements(p_attachments) AS elem
    LOOP
      INSERT INTO public.custom_request_attachments (
        custom_request_id, storage_path, file_type, file_size_bytes, uploaded_by
      ) VALUES (
        v_req_id, v_att.storage_path, v_att.file_type, v_att.file_size_bytes, v_customer_id
      );
    END LOOP;
  END IF;

  INSERT INTO public.communication_logs (custom_request_id, channel, event_type, summary, actor_profile_id)
  VALUES (v_req_id, 'website_portal', 'custom_request_submitted', 'Custom fashion request submitted.', v_customer_id);

  RETURN v_req_id;
END;
$$;
REVOKE ALL ON FUNCTION public.create_custom_request(
  text, uuid, text, text, text, text, text, text, text, text, jsonb, date, jsonb
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_custom_request(
  text, uuid, text, text, text, text, text, text, text, text, jsonb, date, jsonb
) TO authenticated, service_role;

-- [R8] update_product_stock(...)
CREATE OR REPLACE FUNCTION public.update_product_stock(
  p_product_id uuid,
  p_new_stock_quantity integer,
  p_new_status text DEFAULT NULL,
  p_reason text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_product public.products%ROWTYPE;
  v_held_qty integer;
  v_target_status text;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may update stock.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_product FROM public.products WHERE id = p_product_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Product not found.' USING ERRCODE = 'P0002';
  END IF;

  SELECT COALESCE(pg_catalog.sum(r.quantity), 0)::integer INTO v_held_qty
  FROM public.inventory_reservations r
  WHERE r.product_id = p_product_id AND r.status = 'held' AND r.expires_at > pg_catalog.now();

  IF p_new_stock_quantity < v_held_qty THEN
    RAISE EXCEPTION 'Cannot reduce stock (%) below active held reservations (%).', p_new_stock_quantity, v_held_qty
      USING ERRCODE = 'P0001';
  END IF;

  v_target_status := COALESCE(p_new_status, v_product.status);
  IF v_product.is_one_of_one AND p_new_stock_quantity > 1 THEN
    RAISE EXCEPTION 'One-of-one items cannot exceed stock_quantity = 1.' USING ERRCODE = '23514';
  END IF;

  UPDATE public.products
  SET stock_quantity = p_new_stock_quantity, status = v_target_status, updated_at = pg_catalog.now()
  WHERE id = p_product_id;

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (
    v_admin_id, 'product.stock_updated', 'products', p_product_id,
    pg_catalog.jsonb_build_object(
      'old_stock', v_product.stock_quantity, 'new_stock', p_new_stock_quantity,
      'old_status', v_product.status, 'new_status', v_target_status, 'reason', p_reason
    )
  );

  RETURN p_product_id;
END;
$$;
REVOKE ALL ON FUNCTION public.update_product_stock(uuid, integer, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_product_stock(uuid, integer, text, text) TO authenticated, service_role;

-- [R9] record_agreement_version(...)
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
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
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
    RAISE EXCEPTION 'Exactly one of order_id or custom_request_id must be supplied.' USING ERRCODE = '22023';
  END IF;

  IF p_order_id IS NOT NULL THEN
    SELECT * INTO v_order FROM public.orders WHERE id = p_order_id FOR UPDATE;
    IF NOT FOUND OR v_order.status IN ('expired', 'cancelled', 'completed') OR v_order.reservation_expires_at <= v_now THEN
      RAISE EXCEPTION 'Thrift order is expired, cancelled, or closed.' USING ERRCODE = 'P0001';
    END IF;
    IF p_payment_arrangement <> 'full_upfront' THEN
      RAISE EXCEPTION 'Thrift orders require full_upfront payment arrangement.' USING ERRCODE = '23514';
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
    SELECT COALESCE(MAX(version_number), 0) + 1 INTO v_next_ver
    FROM public.agreement_versions WHERE agreement_id = v_agreement_id;

    UPDATE public.agreement_versions
    SET customer_decision = 'superseded', customer_decided_at = v_now
    WHERE agreement_id = v_agreement_id AND customer_decision = 'pending';

    UPDATE public.agreements
    SET status = 'pending_customer_confirmation', updated_at = v_now
    WHERE id = v_agreement_id;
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
      SELECT
        (elem ->> 'installment_number')::integer AS installment_number,
        (elem ->> 'label') AS label,
        (elem ->> 'amount_minor')::integer AS amount_minor,
        (elem ->> 'due_date')::date AS due_date
      FROM pg_catalog.jsonb_array_elements(p_schedule_items) AS elem
    LOOP
      INSERT INTO public.payment_schedule_items (
        agreement_version_id, installment_number, label, amount_minor, due_date
      ) VALUES (
        v_version_id, v_item.installment_number, v_item.label, v_item.amount_minor, v_item.due_date
      );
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

-- [R10] confirm_agreement_version(...) (service_role ONLY)
CREATE OR REPLACE FUNCTION public.confirm_agreement_version(
  p_agreement_version_id uuid,
  p_decision text,
  p_confirmed_by_customer_id uuid,
  p_confirmed_via text,
  p_decision_note text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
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
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'confirm_agreement_version requires service_role.' USING ERRCODE = '42501';
  END IF;

  IF p_decision NOT IN ('confirmed', 'declined') THEN
    RAISE EXCEPTION 'Decision must be confirmed or declined.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_version FROM public.agreement_versions WHERE id = p_agreement_version_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Agreement version not found.' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_agreement FROM public.agreements WHERE id = v_version.agreement_id FOR UPDATE;
  IF v_agreement.current_version_id IS DISTINCT FROM v_version.id OR v_version.customer_decision <> 'pending' THEN
    RAISE EXCEPTION 'Only the current pending agreement version may be decided.' USING ERRCODE = 'P0001';
  END IF;

  IF v_agreement.order_id IS NOT NULL THEN
    SELECT * INTO v_order FROM public.orders WHERE id = v_agreement.order_id FOR UPDATE;
    IF v_order.status IN ('expired', 'cancelled') OR v_order.reservation_expires_at <= v_now THEN
      RAISE EXCEPTION 'Cannot confirm an expired or cancelled thrift order.' USING ERRCODE = 'P0001';
    END IF;
    IF v_order.customer_id IS NOT NULL AND p_confirmed_by_customer_id IS NOT NULL AND p_confirmed_by_customer_id IS DISTINCT FROM v_order.customer_id THEN
      RAISE EXCEPTION 'Order ownership mismatch.' USING ERRCODE = '42501';
    END IF;
  ELSE
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = v_agreement.custom_request_id FOR UPDATE;
    IF p_confirmed_by_customer_id IS DISTINCT FROM v_custom.customer_id THEN
      RAISE EXCEPTION 'Custom request ownership mismatch.' USING ERRCODE = '42501';
    END IF;
  END IF;

  UPDATE public.agreement_versions
  SET customer_decision = p_decision,
      confirmed_by_customer_id = p_confirmed_by_customer_id,
      confirmed_via = p_confirmed_via,
      customer_decided_at = v_now,
      customer_decision_note = p_decision_note
  WHERE id = v_version.id;

  UPDATE public.agreements
  SET status = p_decision, updated_at = v_now
  WHERE id = v_agreement.id;

  IF v_agreement.order_id IS NOT NULL THEN
    IF p_decision = 'confirmed' THEN
      UPDATE public.orders
      SET agreed_total_minor = v_version.total_agreed_minor, status = 'agreement_confirmed', updated_at = v_now
      WHERE id = v_agreement.order_id;
    ELSE
      UPDATE public.orders SET status = 'negotiating', updated_at = v_now WHERE id = v_agreement.order_id;
    END IF;
    INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_agreement.order_id, 'website_portal', 'agreement_' || p_decision, 'Customer ' || p_decision || ' agreement v' || v_version.version_number || '.', p_confirmed_by_customer_id);
  ELSE
    IF p_decision = 'confirmed' THEN
      v_outstanding := pg_catalog.greatest(v_version.total_agreed_minor - v_custom.amount_verified_minor, 0);
      v_pay_status := CASE
        WHEN v_custom.amount_verified_minor >= v_version.total_agreed_minor THEN 'fully_verified'
        WHEN v_custom.amount_verified_minor > 0 THEN 'partially_verified'
        ELSE 'unpaid'
      END;
      v_next_status := CASE
        WHEN v_custom.status IN ('in_production', 'fitting_ready', 'ready_for_delivery') AND v_outstanding > 0 THEN 'payment_pending'
        WHEN v_custom.status IN ('in_production', 'fitting_ready', 'ready_for_delivery') AND v_outstanding = 0 THEN v_custom.status
        ELSE 'agreement_confirmed'
      END;
      UPDATE public.custom_requests
      SET agreed_total_minor = v_version.total_agreed_minor,
          outstanding_balance_minor = v_outstanding,
          payment_verification_status = v_pay_status,
          status = v_next_status,
          updated_at = v_now
      WHERE id = v_agreement.custom_request_id;
    ELSE
      UPDATE public.custom_requests SET status = 'negotiating', updated_at = v_now WHERE id = v_agreement.custom_request_id;
    END IF;
    INSERT INTO public.communication_logs (custom_request_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_agreement.custom_request_id, 'website_portal', 'agreement_' || p_decision, 'Customer ' || p_decision || ' agreement v' || v_version.version_number || '.', p_confirmed_by_customer_id);
  END IF;

  RETURN v_version.id;
END;
$$;
REVOKE ALL ON FUNCTION public.confirm_agreement_version(uuid, text, uuid, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_agreement_version(uuid, text, uuid, text, text) TO service_role;

-- [R11] submit_payment_claim(...) (service_role ONLY for customer/guest /api/payments/claim)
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
  p_actor_profile_id uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_payment_id uuid := gen_random_uuid();
  v_status text := CASE WHEN p_proof_storage_path IS NOT NULL THEN 'proof_submitted' ELSE 'claimed' END;
BEGIN
  IF NOT (
    pg_catalog.current_setting('request.jwt.claim.role', true) = 'service_role'
    OR (NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '') IS NULL
        AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'submit_payment_claim requires service_role.' USING ERRCODE = '42501';
  END IF;

  IF p_order_id IS NOT NULL THEN
    PERFORM 1 FROM public.orders WHERE id = p_order_id FOR UPDATE;
  ELSE
    PERFORM 1 FROM public.custom_requests WHERE id = p_custom_request_id FOR UPDATE;
  END IF;

  INSERT INTO public.payments (
    id, order_id, custom_request_id, agreement_version_id, payment_schedule_item_id,
    payment_type, method, amount_minor, status, customer_claim_reference, proof_storage_path
  ) VALUES (
    v_payment_id, p_order_id, p_custom_request_id, p_agreement_version_id, p_payment_schedule_item_id,
    p_payment_type, p_method, p_amount_minor, v_status, p_claim_reference, p_proof_storage_path
  );

  IF p_order_id IS NOT NULL THEN
    UPDATE public.orders SET status = 'payment_pending', updated_at = pg_catalog.now()
    WHERE id = p_order_id AND status = 'agreement_confirmed';
    INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
    VALUES (p_order_id, 'website_portal', 'payment_' || v_status, 'Customer submitted payment claim/proof awaiting admin verification.', p_actor_profile_id);
  ELSE
    UPDATE public.custom_requests SET status = 'payment_pending', updated_at = pg_catalog.now()
    WHERE id = p_custom_request_id AND status = 'agreement_confirmed';
    INSERT INTO public.communication_logs (custom_request_id, channel, event_type, summary, actor_profile_id)
    VALUES (p_custom_request_id, 'website_portal', 'payment_' || v_status, 'Customer submitted payment claim/proof awaiting admin verification.', p_actor_profile_id);
  END IF;

  RETURN v_payment_id;
END;
$$;
REVOKE ALL ON FUNCTION public.submit_payment_claim(
  uuid, uuid, uuid, uuid, text, text, integer, text, text, uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.submit_payment_claim(
  uuid, uuid, uuid, uuid, text, text, integer, text, text, uuid
) TO service_role;

-- [R12] verify_payment(...) -- Idempotent, deadlock-free, 100% thrift 24h & custom balance enforcement
CREATE OR REPLACE FUNCTION public.verify_payment(
  p_payment_id uuid,
  p_verification_note text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_pay public.payments%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_custom public.custom_requests%ROWTYPE;
  v_res record;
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
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Payment not found.' USING ERRCODE = 'P0002';
  END IF;

  -- Idempotency fast path if already verified
  IF v_pay.status = 'verified' THEN
    RETURN v_pay.id;
  END IF;

  IF v_pay.order_id IS NOT NULL THEN
    -- Lock products in canonical ID order BEFORE reservations/payments to prevent deadlocks
    FOR v_pid IN
      SELECT DISTINCT r.product_id FROM public.inventory_reservations r
      WHERE r.order_id = v_pay.order_id ORDER BY r.product_id ASC
    LOOP
      PERFORM 1 FROM public.products WHERE id = v_pid FOR UPDATE;
    END LOOP;

    SELECT * INTO v_order FROM public.orders WHERE id = v_pay.order_id FOR UPDATE;
    SELECT * INTO v_pay FROM public.payments WHERE id = p_payment_id FOR UPDATE;

    -- Re-check idempotency after acquiring lock
    IF v_pay.status = 'verified' THEN
      RETURN v_pay.id;
    END IF;
    IF v_pay.status NOT IN ('claimed', 'proof_submitted') THEN
      RAISE EXCEPTION 'Payment in status % cannot be verified.', v_pay.status USING ERRCODE = 'P0001';
    END IF;
    IF v_order.status IN ('expired', 'cancelled') OR v_order.reservation_expires_at <= v_now THEN
      RAISE EXCEPTION 'Cannot verify payment after 24-hour reservation expiry or cancellation.' USING ERRCODE = 'P0001';
    END IF;
    IF v_order.agreed_total_minor IS NULL OR v_pay.amount_minor <> v_order.agreed_total_minor THEN
      RAISE EXCEPTION 'Thrift verification requires 100%% of agreed_total_minor.' USING ERRCODE = '23514';
    END IF;

    UPDATE public.payments
    SET status = 'verified', verified_by_admin_id = v_admin_id, verified_at = v_now,
        verification_note = p_verification_note, updated_at = v_now
    WHERE id = v_pay.id;

    FOR v_res IN
      SELECT * FROM public.inventory_reservations
      WHERE order_id = v_order.id AND status = 'held'
      ORDER BY product_id ASC FOR UPDATE
    LOOP
      IF v_res.expires_at <= v_now THEN
        RAISE EXCEPTION 'Reservation % has already expired.', v_res.id USING ERRCODE = 'P0001';
      END IF;

      UPDATE public.inventory_reservations
      SET status = 'converted', resolved_at = v_now
      WHERE id = v_res.id;

      UPDATE public.products
      SET stock_quantity = stock_quantity - v_res.quantity,
          status = CASE WHEN stock_quantity - v_res.quantity = 0 THEN 'sold' ELSE 'active' END,
          updated_at = v_now
      WHERE id = v_res.product_id AND stock_quantity >= v_res.quantity;

      IF NOT FOUND THEN
        RAISE EXCEPTION 'Physical stock insufficient to convert reservation for product %.', v_res.product_id
          USING ERRCODE = 'P0001';
      END IF;
    END LOOP;

    UPDATE public.orders SET status = 'payment_verified', updated_at = v_now WHERE id = v_order.id;
    INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_order.id, 'website_portal', 'payment_verified', '100% thrift payment verified and inventory converted.', v_admin_id);
  ELSE
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = v_pay.custom_request_id FOR UPDATE;
    SELECT * INTO v_pay FROM public.payments WHERE id = p_payment_id FOR UPDATE;

    IF v_pay.status = 'verified' THEN
      RETURN v_pay.id;
    END IF;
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
      WHEN v_verified_sum > 0 THEN 'partially_verified'
      ELSE 'unpaid'
    END;

    SELECT MIN(psi.due_date) INTO v_next_due
    FROM public.agreements a
    JOIN public.payment_schedule_items psi ON psi.agreement_version_id = a.current_version_id
    WHERE a.custom_request_id = v_custom.id
      AND NOT EXISTS (
        SELECT 1 FROM public.payments pay
        WHERE pay.payment_schedule_item_id = psi.id AND pay.status = 'verified'
      );

    UPDATE public.custom_requests
    SET amount_verified_minor = v_verified_sum,
        outstanding_balance_minor = v_outstanding,
        payment_verification_status = v_pay_status,
        next_payment_deadline = v_next_due,
        updated_at = v_now
    WHERE id = v_custom.id;

    INSERT INTO public.communication_logs (custom_request_id, channel, event_type, summary, actor_profile_id)
    VALUES (v_custom.id, 'website_portal', 'payment_verified', 'Custom fashion payment verified (' || v_pay_status || ').', v_admin_id);
  END IF;

  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (v_admin_id, 'payment.verified', 'payments', v_pay.id,
    pg_catalog.jsonb_build_object('amount_minor', v_pay.amount_minor, 'order_id', v_pay.order_id, 'custom_request_id', v_pay.custom_request_id));

  RETURN v_pay.id;
END;
$$;
REVOKE ALL ON FUNCTION public.verify_payment(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.verify_payment(uuid, text) TO authenticated, service_role;

-- [R13] release_expired_reservations() (service_role ONLY Cron sweep, atomic multi-item)
CREATE OR REPLACE FUNCTION public.release_expired_reservations()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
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

  SELECT ARRAY(
    SELECT DISTINCT r.order_id
    FROM public.inventory_reservations r
    WHERE r.status = 'held' AND r.expires_at <= v_now
  ) INTO v_expired_order_ids;

  IF v_expired_order_ids IS NULL OR pg_catalog.array_length(v_expired_order_ids, 1) IS NULL THEN
    RETURN 0;
  END IF;

  SELECT ARRAY(
    SELECT DISTINCT r.product_id
    FROM public.inventory_reservations r
    WHERE r.order_id = ANY(v_expired_order_ids) AND r.status = 'held'
    ORDER BY r.product_id ASC
  ) INTO v_lock_pids;

  FOREACH v_pid IN ARRAY v_lock_pids LOOP
    PERFORM 1 FROM public.products WHERE id = v_pid FOR UPDATE;
  END LOOP;

  FOR v_order IN
    SELECT * FROM public.orders WHERE id = ANY(v_expired_order_ids) ORDER BY id ASC FOR UPDATE
  LOOP
    IF v_order.status IN ('pending_whatsapp', 'negotiating', 'agreement_pending', 'agreement_confirmed', 'payment_pending') THEN
      UPDATE public.inventory_reservations
      SET status = 'expired', expired_at = v_now, resolved_at = v_now, expiry_notified_at = v_now
      WHERE order_id = v_order.id AND status = 'held';

      UPDATE public.orders
      SET status = 'expired', expired_at = v_now, updated_at = v_now
      WHERE id = v_order.id;

      UPDATE public.agreements
      SET status = 'expired', updated_at = v_now
      WHERE order_id = v_order.id AND status = 'pending_customer_confirmation';

      INSERT INTO public.communication_logs (order_id, channel, event_type, summary)
      VALUES (v_order.id, 'website_portal', 'reservation_expired', '24-hour reservation expired via scheduled sweep.');

      INSERT INTO public.notification_logs (order_id, profile_id, channel, event_type, attempt_status)
      SELECT v_order.id, v_order.customer_id, ch, 'reservation_expired', 'queued'
      FROM unnest(
        CASE v_order.notification_preference
          WHEN 'both' THEN ARRAY['whatsapp', 'email']
          WHEN 'email_only' THEN ARRAY['email']
          ELSE ARRAY['whatsapp']
        END
      ) AS ch;

      v_expired_count := v_expired_count + 1;
    END IF;
  END LOOP;

  UPDATE public.products p
  SET status = 'active', updated_at = v_now
  WHERE p.id = ANY(v_lock_pids)
    AND p.is_one_of_one = true
    AND p.status = 'reserved'
    AND p.stock_quantity > 0
    AND NOT EXISTS (
      SELECT 1 FROM public.inventory_reservations r
      WHERE r.product_id = p.id AND r.status = 'held' AND r.expires_at > v_now
    );

  RETURN v_expired_count;
END;
$$;
REVOKE ALL ON FUNCTION public.release_expired_reservations() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.release_expired_reservations() TO service_role;

-- [R14] submit_thrift_return_request(...) (service_role ONLY)
CREATE OR REPLACE FUNCTION public.submit_thrift_return_request(
  p_request_number text,
  p_order_id uuid,
  p_order_item_id uuid,
  p_claim_category text,
  p_request_type text,
  p_requested_resolution text,
  p_customer_reason text,
  p_evidence_items jsonb DEFAULT '[]'::jsonb,
  p_uploaded_by_profile_id uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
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
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found.' USING ERRCODE = 'P0002';
  END IF;

  SELECT COALESCE(d.delivered_at, d.collected_at) INTO v_receipt_at
  FROM public.deliveries d
  WHERE d.order_id = p_order_id AND d.status IN ('delivered', 'collected')
  ORDER BY COALESCE(d.delivered_at, d.collected_at) DESC
  LIMIT 1;

  IF v_receipt_at IS NULL THEN
    RAISE EXCEPTION 'Return requests require a stamped delivered_at or collected_at timestamp.' USING ERRCODE = 'P0001';
  END IF;

  IF p_order_item_id IS NOT NULL THEN
    SELECT * INTO v_item FROM public.order_items WHERE id = p_order_item_id AND order_id = p_order_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Order item does not belong to order.' USING ERRCODE = '23503';
    END IF;
    v_orig_pid := v_item.product_id;
    v_snapshot := pg_catalog.jsonb_build_object(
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
      SELECT
        (elem ->> 'storage_path') AS storage_path,
        (elem ->> 'mime_type') AS mime_type,
        (elem ->> 'file_size_bytes')::integer AS file_size_bytes
      FROM pg_catalog.jsonb_array_elements(p_evidence_items) AS elem
    LOOP
      INSERT INTO public.thrift_return_evidence (
        return_request_id, order_id, storage_path, mime_type, file_size_bytes, uploaded_by_profile_id
      ) VALUES (
        v_ret_id, p_order_id, v_ev.storage_path, v_ev.mime_type, v_ev.file_size_bytes, p_uploaded_by_profile_id
      );
    END LOOP;
  END IF;

  INSERT INTO public.communication_logs (order_id, channel, event_type, summary, actor_profile_id)
  VALUES (p_order_id, 'website_portal', 'return_requested', 'Return/complaint ' || p_request_number || ' submitted (' || p_claim_category || ').', p_uploaded_by_profile_id);

  RETURN v_ret_id;
END;
$$;
REVOKE ALL ON FUNCTION public.submit_thrift_return_request(
  text, uuid, uuid, text, text, text, text, jsonb, uuid
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.submit_thrift_return_request(
  text, uuid, uuid, text, text, text, text, jsonb, uuid
) TO service_role;

-- [R15] decide_thrift_return_request(...) (never auto-reactivates returned thrift stock)
CREATE OR REPLACE FUNCTION public.decide_thrift_return_request(
  p_return_request_id uuid,
  p_status text,
  p_decision_reason text,
  p_approved_amount_minor integer DEFAULT NULL,
  p_replacement_product_id uuid DEFAULT NULL,
  p_returned_item_condition_notes text DEFAULT NULL,
  p_external_handling_note text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.now();
  v_ret public.thrift_return_requests%ROWTYPE;
BEGIN
  IF v_admin_id IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only an authorized admin may decide return requests.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_ret FROM public.thrift_return_requests WHERE id = p_return_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Return request not found.' USING ERRCODE = 'P0002';
  END IF;

  UPDATE public.thrift_return_requests
  SET status = p_status,
      decision_reason = p_decision_reason,
      approved_amount_minor = p_approved_amount_minor,
      exchange_replacement_product_id = p_replacement_product_id,
      returned_item_condition_notes = COALESCE(p_returned_item_condition_notes, returned_item_condition_notes),
      decided_by_admin_id = COALESCE(decided_by_admin_id, v_admin_id),
      decided_at = COALESCE(decided_at, v_now),
      completed_externally_at = CASE WHEN p_status = 'completed_externally' THEN COALESCE(completed_externally_at, v_now) ELSE completed_externally_at END,
      external_handling_note = COALESCE(p_external_handling_note, external_handling_note),
      updated_at = v_now
  WHERE id = p_return_request_id;

  -- Deliberately NEVER alters original product status back to 'active'
  INSERT INTO public.admin_audit_logs (actor_id, action, entity_type, entity_id, changes)
  VALUES (
    v_admin_id, 'return.decided', 'thrift_return_requests', p_return_request_id,
    pg_catalog.jsonb_build_object('old_status', v_ret.status, 'new_status', p_status, 'approved_amount_minor', p_approved_amount_minor)
  );

  RETURN p_return_request_id;
END;
$$;
REVOKE ALL ON FUNCTION public.decide_thrift_return_request(
  uuid, text, text, integer, uuid, text, text
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.decide_thrift_return_request(
  uuid, text, text, integer, uuid, text, text
) TO authenticated, service_role;

-- [R16] update_notification_preference(...) (service_role ONLY for validated server endpoint)
CREATE OR REPLACE FUNCTION public.update_notification_preference(
  p_order_id uuid,
  p_custom_request_id uuid,
  p_notification_preference text,
  p_email text DEFAULT NULL,
  p_whatsapp_number text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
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
    SET notification_preference = p_notification_preference,
        customer_email = COALESCE(p_email, customer_email),
        customer_whatsapp = COALESCE(p_whatsapp_number, customer_whatsapp),
        updated_at = v_now
    WHERE id = p_order_id;
  ELSE
    SELECT * INTO v_custom FROM public.custom_requests WHERE id = p_custom_request_id FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Custom request not found.' USING ERRCODE = 'P0002';
    END IF;
    UPDATE public.profiles
    SET email = COALESCE(p_email, email),
        whatsapp_number = COALESCE(p_whatsapp_number, whatsapp_number),
        notification_preference = p_notification_preference,
        updated_at = v_now
    WHERE id = v_custom.customer_id;

    UPDATE public.custom_requests
    SET notification_preference = p_notification_preference, updated_at = v_now
    WHERE id = p_custom_request_id;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.update_notification_preference(uuid, uuid, text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.update_notification_preference(uuid, uuid, text, text, text) TO service_role;
```

---

## 5. Migration Sequence & Type-Generation Checkpoints

1. `YYYYMMDDHHMMSS_01_helpers_profiles_auth.sql` — Schema privileges, `profiles`, `is_admin()`, `get_my_profile_role()`, `set_updated_at()`, `handle_new_user()`, `prevent_role_escalation()`, RLS.
2. `YYYYMMDDHHMMSS_02_catalog_and_measurements.sql` — `categories`, `products`, `product_images`, `customer_measurements` (`UNIQUE (id, customer_id)`), `get_public_product_availability()`, split `anon`/`authenticated` catalog RLS.
3. `YYYYMMDDHHMMSS_03_orders_reservations_guest_access.sql` — `orders`, `order_items` (`UNIQUE (id, order_id)`), `inventory_reservations` (`lock_inventory_reservation_lifecycle`), `order_access_tokens`, `order_recovery_challenges`, default-deny RLS.
4. `YYYYMMDDHHMMSS_04_custom_requests_and_attachments.sql` — `custom_requests`, `custom_request_attachments`, `validate_custom_request_integrity()`, `validate_profile_contact_guard()`, `validate_custom_attachment_ownership()`, RLS.
5. `YYYYMMDDHHMMSS_05_agreements_and_schedules.sql` — `agreements`, `agreement_versions` (`UNIQUE (id, agreement_id)`), deferred `fk_agreements_current_version_same_agreement`, `payment_schedule_items`, immutability triggers, RLS.
6. `YYYYMMDDHHMMSS_06_payments_deliveries_returns_logs.sql` — `payments` (`uq_payments_one_verified_per_thrift_order`, `uq_payments_verified_schedule_item`, `validate_payment_integrity`), `deliveries` (`validate_delivery_integrity`), `thrift_return_requests` (`UNIQUE (id, order_id)`, `validate_thrift_return_integrity`, deferred `trg_verify_return_evidence_commit`), `thrift_return_evidence` (composite FK + `trg_sync_return_evidence_count`), `communication_logs`, `notification_logs`, `admin_audit_logs`, RLS.
7. `YYYYMMDDHHMMSS_07_storage_buckets_and_policies.sql` — 5 buckets (`pattern-deliverables` size pending owner decision) + `product-media` policies only.
8. `YYYYMMDDHHMMSS_08_atomic_rpcs_and_admin_bootstrap.sql` — Remaining 13 atomic RPCs (`bootstrap_initial_admin` .. `update_notification_preference`) + strict `REVOKE`/`GRANT`.
9. `supabase/seed.sql` — Structural categories only.
- **Checkpoints**: Link CLI (`Step 4B`), push migrations, run `supabase gen types typescript --linked > src/types/database.ts`, parameterize `src/lib/supabase/{client,server,admin}.ts` with `SupabaseClient<Database>`, run `npm run typecheck`, `npm run lint`, and `npm run build`. Rollbacks use forward-compensating `YYYYMMDDHHMMSS_revert_<change>.sql`.

---

## 6. Business Logic Analysis (Phase 1 Parity Confirmed)

- **24h Reservations & Multi-Item Expiry**: Non-extendable `created_at + 24h`; atomic multi-item order sweep in both `create_order_with_reservation()` and `release_expired_reservations()`; `products.stock_quantity` decremented only once on `'converted'` verified payment.
- **Thrift vs. Custom Payments**: Thrift enforces `payment_type = 'full'`, bans pay-on-pickup/delivery/partials, enforces `uq_payments_one_verified_per_thrift_order`, blocks dispatch/pickup until verified, and hides bank details before `agreement_confirmed`. Custom allows `full_upfront` / `deposit_and_balance` / `instalments` while blocking `in_production` until 100% (`fully_verified`, `outstanding_balance_minor = 0`).
- **Agreements & Measurements**: Append-only `agreement_versions` (`fk_agreements_current_version_same_agreement`), inches-only (`'in'`) measurements (`saved_measurement_id` owner-verified), never sent in `wa.me` links.
- **Returns, Misdescribed Items & Returned Stock**: No-refund default + separate `significantly_different_from_description` workflow, composite `(order_item_id, order_id)` & `(return_request_id, order_id)` FKs, `>= 1` photo enforced at commit, `delivered_at`/`collected_at` + 24h deadline, owner-only decisions, off-website settlement, never auto-reactivated.
- **Guest Access & Notifications**: SHA-256 `order_access_tokens` + HMAC `HttpOnly` cookie + WhatsApp OTP (`order_recovery_challenges`), no-default active `notification_preference` across `orders` and `custom_requests` + `profiles` clearing protection.

---

## 7. Security & Risk Summary

- Fixed `current_user` bug inside `SECURITY DEFINER` across `prevent_role_escalation()` (`SECURITY INVOKER`) and `service_role`-only RPCs (`request.jwt.claim.role` + `session_user` guard).
- Eliminated `profiles` RLS recursion via `get_my_profile_role()` (and no `FORCE ROW LEVEL SECURITY`).
- Fixed `anon` catalog browsing (`TO anon` policies never invoke `is_admin()`).
- Eliminated multi-item deadlock / half-expired order bugs and double-decrement payment races.
- Remaining operational note: `pattern-deliverables` size cap and merchant bank configuration store remain open owner decisions; Phase 1 docs still reflect pre-Next.js workspace notes until separately synced.

---

## 8. Comprehensive Verification Matrix (To Execute in Step 4B / Phase 6)

| Workflow | Positive Test | Negative Security Test | Concurrent Transaction Test | Expected PostgreSQL / HTTP Result |
| :--- | :--- | :--- | :--- | :--- |
| **Role Escalation & Bootstrap** | `service_role` calls `bootstrap_initial_admin()` once for verified `seyontovisode2@gmail.com`; admin calls `grant_admin_role()`. | `anon`/`authenticated` calls `bootstrap_initial_admin()`; customer runs `UPDATE profiles SET role='admin'`; repeat `bootstrap_initial_admin()` call. | Two concurrent `bootstrap_initial_admin()` calls serialize under advisory lock; second fails cleanly. | Positive: `200` + `admin.bootstrapped` audit row. Negative: PG `42501` (`permission denied` / `Unauthorized`) / HTTP `403`. |
| **Catalog & RLS** | `anon` queries active/reserved `categories`, `products`, `product_images` + `get_public_product_availability()`. | `anon` queries `orders`, `profiles`, `order_access_tokens`, `order_recovery_challenges`, or draft `products`. | Storefront reads availability while concurrent checkout holds item. | Positive: active/reserved catalog only. Negative: empty set or PG `42501` (`permission denied`). |
| **Thrift Reservations & Expiry** | Single & multi-item thrift orders reserve `qty <= remaining_stock`; `release_expired_reservations()` expires unpaid multi-item order completely. | Requesting `qty > remaining_stock`; calling `create_order_with_reservation()` as `authenticated`; extending `expires_at`. | (a) Two concurrent 3-unit requests on `stock_quantity=5`; (b) two concurrent requests for last 1 unit; (c) expired multi-item order `(P1, P2)` swept when `O2` requests `P2`. | Positive: `201` + `held`. Concurrent losers / insufficient stock: PG `P0001` / `23505` / HTTP `409 Conflict`. Extension/direct call: `23514` / `42501`. |
| **Agreements & FKs** | Admin calls `record_agreement_version()`; customer confirms via `confirm_agreement_version()`; amendment (`v2`) re-gates `in_production` if total rises. | Setting `agreements.current_version_id` to another agreement's version; updating confirmed `agreement_versions` or `payment_schedule_items`. | Concurrent confirm + revision version append serialize under `agreements` `FOR UPDATE`. | Cross-agreement FK: PG `23503`. Mutation of frozen terms: `42501`. Late confirm on expired order: `P0001` / `409`. |
| **Payments & Idempotency** | Admin calls `verify_payment()` once; thrift `stock_quantity` decrements by `qty` (`'converted'`); custom instalments advance `'partially_verified'` → `'fully_verified'`. | Customer self-updates `payments.status='verified'`; partial thrift payment; claim before `agreement_confirmed` or after 24h expiry; two verified payments on same thrift order. | Two concurrent/sequential `verify_payment()` calls for the same payment ID; two concurrent verifications of two different payments on same thrift order. | Duplicate call on same payment: idempotent return, **1** stock decrement total. Second verified payment on thrift order: PG `23505`. Partial/late/unauth: `23514` / `P0001` / `42501`. |
| **Deliveries & Custom Gate** | Admin sets custom `in_production` and marks `deliveries` `'dispatched'`/`'delivered'`/`'collected'` only after 100% verified payment. | Transitioning custom request to `in_production` while `'partially_verified'`; marking thrift pickup `'ready_for_pickup'` before payment verified; mismatched `agreement_version_id`. | Concurrent `verify_payment()` + `deliveries` update. | Blocked until paid: PG `23514` / `P0001`. |
| **Custom Requests & Profiles** | Registered customer creates request in `'in'` with valid contact preference; `saved_measurement_id` owned by caller. | Using `cm` units; passing another user's `saved_measurement_id`; clearing `profiles.whatsapp_number` while active custom request needs it. | Concurrent profile channel clear + custom request insert serialize on `profiles FOR UPDATE`. | Invalid units/cleared channel: `23514`. Cross-owner measurement: `42501`. |
| **Returns & Evidence** | `submit_thrift_return_request()` inserts request + 2 photos atomically (`evidence_count = 2`); `decide_thrift_return_request()` leaves `products` non-active. | Zero-photo exchange/misdescribed claim; spoofed `evidence_count=1` with 0 child rows; mismatched `order_id` on evidence; non-admin `decide_thrift_return_request()`. | Concurrent photo deletion while return active. | Zero photos / commit mismatch / last-photo delete: PG `23514`. Cross-order item/evidence: `23503`. Non-admin decision: `42501`. |
| **Private Storage** | Owner/verified guest gets short-TTL signed URL via `/api/uploads/sign`; custom `pattern-deliverables` read allowed only after 100% paid + delivered. | Direct client `anon`/`authenticated` `storage.from('payment-proofs').list()`; unpaid customer reading `pattern-deliverables`; `..` path traversal. | N/A | Direct bucket access: RLS `403`. Traversal / invalid path: PG `22023` / HTTP `403`. |

---

## 9. Final Readiness Assessment & Remaining Owner Decisions

### Remaining Owner Decisions (Not Assumed in This Plan)
1. **`pattern-deliverables` Maximum Upload Size**: Decide exact byte cap (e.g., 5 MB vs. 25 MB for multi-sheet PDF/ZIP patterns) prior to executing Migration 7.
2. **Merchant Bank Account Configuration Store**: Decide where verified TIANAH EMPIRE bank transfer details reside (server-only env vars vs. protected admin config table) before Phase 4 display.
3. **Legal Compliance Review**: Complete formal legal review of the Thrift No-Refund Default, 24-Hour Discretionary Exchange, and 24-Hour Misdescribed-Item Policies before launch.
4. **Transactional Email Provider Selection** *(Phase 4)*: Select vendor for checkout/lost-link/`email_only`/`both` emails.
5. **WhatsApp Cloud API / OTP Provider Selection** *(Phase 4)*: Select vendor for automated WhatsApp alerts and `/orders/recover` OTPs.
6. **Remaining Runtime Env Vars** *(Phases 3–5)*: Owner configuration of `NEXT_PUBLIC_WHATSAPP_BUSINESS_NUMBER`, `NEXT_PUBLIC_APP_URL`, `CRON_SECRET`, and `GUEST_SESSION_SECRET` in `.env.local` / Vercel.

### Readiness Verdict
- **Status**: **TECHNICAL SPECIFICATION COMPLETE — AWAITING OWNER REVIEW & EXPLICIT APPROVAL**
- **Step 4B Gate**: Step 4B is **not** approved automatically. Upon owner approval of V3 and confirmation of the `pattern-deliverables` upload size limit, Step 4B may proceed to initialize `supabase/config.toml`, author the 8 migration files + `supabase/seed.sql`, push migrations, run the Section 8 database verification checks, and generate `src/types/database.ts`.
