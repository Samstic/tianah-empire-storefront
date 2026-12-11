# TIANAH EMPIRE — Security & Supabase RLS Architecture

> **Document Status**: Phase 1 Reconciled Security Design (Awaiting Formal Owner Approval).  
> **Master Specification**: Synchronized with `TIANAH_EMPIRE_ARCHITECTURE.md` (Single Source of Truth).  
> **Existing Workspace State**: No auth handlers, RLS policies, or Supabase Storage buckets exist yet.

---

## 1. Roles & Access-Control Strategy

| Role | Scope | Access Model |
| :--- | :--- | :--- |
| **`anon` (Guest Visitor)** | Public storefront & guest thrift order request | Reads active/reserved catalog (`products`, `categories`, `product_images`). Cannot browse `orders`, `payments`, `custom_requests`, or `profiles`. Guest order/agreement portals authenticate via SHA-256 `order_access_tokens` + HMAC-SHA256 `HttpOnly` cookie and `/orders/recover` OTP verification. |
| **`authenticated` (`customer`)** | Registered customer (mandatory for Custom Requests) | Manages own `profiles` (role immutable) and `customer_measurements` (inches); views own `orders`, `custom_requests`, `agreements`, `agreement_versions`, `payments`, `deliveries`, non-internal `communication_logs`, and own `notification_logs`. |
| **`authenticated` (`admin`)** | Authorized TIANAH EMPIRE staff (`profiles.role = 'admin'`) | Full operational access to catalog, negotiation queues, agreement versioning, **payment verification**, custom request production, deliveries, returns/complaints, and audit logs. |
| **`service_role`** | Server-only Node/Next.js runtime (`import "server-only"`) | Used strictly in validated server routes for guest thrift order creation, guest cookie exchange/recovery OTPs, hashed-token agreement confirmation, signed Storage URLs, `bootstrap_initial_admin()`, and Cron reservation expiry sweeps. |

### 1.1 Mandatory Rule: Customers Cannot Promote Themselves & Protected Initial Admin Bootstrap
1. `profiles.role` defaults to `'customer'`. Public Auth signup triggers force `role = 'customer'`.
2. **PostgreSQL `BEFORE UPDATE` Trigger (`prevent_role_escalation`)**: Blocks any change to `profiles.role` unless `auth.role() = 'service_role'` OR `public.is_admin()` is true.
3. **RLS `WITH CHECK` Guard**: Customer `UPDATE` policy on `profiles` requires `id = auth.uid()` AND `role = (SELECT p.role FROM public.profiles p WHERE p.id = auth.uid())`.
4. **Protected Initial Admin Bootstrap (`seyontovisode2@gmail.com`) — Explicit Function Permissions**:
   - First-admin setup uses a dedicated server-only procedure (`public.bootstrap_initial_admin()`) rather than an open signup email trigger or pre-user seed row.
   - Uses `SECURITY DEFINER` strictly as necessary to verify `auth.users.email_confirmed_at`, set the initial admin role, and write `admin_audit_logs`, with `SET search_path = pg_catalog, public, auth`.
   - **Mandatory PostgreSQL Privilege Revocation & Grant** *(illustrative pattern; not executed in Phase 1)*:
     ```sql
     REVOKE ALL ON FUNCTION public.bootstrap_initial_admin() FROM PUBLIC, anon, authenticated;
     GRANT EXECUTE ON FUNCTION public.bootstrap_initial_admin() TO service_role;
     ```
   - **Deployment & Transactional Safety**: Browser clients using `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` (even with an `authenticated` session) cannot invoke the function via PostgREST. Server execution uses `SUPABASE_SECRET_KEY` inside an `import "server-only";` module. Inside a single transaction with an advisory lock, the function requires `lower(email) = 'seyontovisode2@gmail.com'`, `email_confirmed_at IS NOT NULL`, and `NOT EXISTS (SELECT 1 FROM public.profiles WHERE role = 'admin')`, updates `role = 'admin'`, writes `admin.bootstrapped` to `admin_audit_logs`, and self-locks permanently—failing cleanly without privilege changes on unauthorized or repeat calls.
   - Future admin promotions must use `public.grant_admin_role(target_profile_id, reason)` (`public.is_admin()`).
5. **Server-Side Admin Gate**: `(admin)/admin/layout.tsx` and `/api/admin/*` call `supabase.auth.getUser()` and re-query `profiles.role === 'admin'` on every request.

### 1.2 Mandatory Rule: Payment Verification, 24h Thrift Payment & Bank Detail Guards
1. **Claim vs. Verification Separation**: Customers submit claims/receipts (`status = 'claimed' | 'proof_submitted'`) via validated server endpoint; admins may also record WhatsApp-received payment evidence (`recorded_by_admin_id`) into private `payment-proofs`.
2. **Admin-Only Verification RLS**: `payments` `UPDATE` is restricted strictly to `public.is_admin()` with `CHECK (status <> 'verified' OR (verified_by_admin_id IS NOT NULL AND verified_at IS NOT NULL))` and a trigger verifying `verified_by_admin_id` has `role = 'admin'`.
3. **Never Auto-Mark Paid**: Opening WhatsApp, uploading a receipt image, or confirming an agreement must **never** mark a payment or order as paid.
4. **Thrift 100% 24-Hour Payment Gate (Delivery & Pickup)**:
   - Every thrift order requires **100% of `agreed_total_minor` verified within the 24-hour reservation window** (`CHECK (order_id IS NULL OR payment_type = 'full')`).
   - Pay-on-pickup, pay-on-delivery, and partial-payment exceptions are prohibited (`method IN ('bank_transfer', 'manual_studio_prepayment')`).
   - Delivery dispatch and studio pickup handover are blocked until payment is verified; claims/verifications on expired holds are rejected.
5. **Custom Fashion Production 100% Gate**: Regardless of negotiated deposits or instalments, DB constraints and server guards block `custom_requests.status = 'in_production'` until 100% of `agreed_total_minor` is verified (`outstanding_balance_minor = 0` and `payment_verification_status = 'fully_verified'`).
6. **Post-Confirmation Bank Details Visibility**: Website bank transfer details are exposed **only** after `agreement_confirmed` (hidden prior to confirmation and on expired thrift holds), and are never hardcoded in source code or docs.

### 1.3 Mandatory Rule: Agreement & Payment-Schedule Immutability
- `agreement_versions` and `payment_schedule_items` rows cannot be edited or deleted to alter negotiated pricing, payment arrangements, instalment amounts, deadlines, delivery fees, or scope.
- Any post-confirmation price, schedule, deadline, or amendment-fee change requires appending `agreement_versions` (`version_number + 1`) and obtaining fresh customer confirmation (transitioning an active custom request back to `'payment_pending'` if the new total exceeds verified payments).

### 1.4 Mandatory Rule: 24-Hour Reservation Immutability & Concurrency Protection
1. **Non-Extendable Deadline**: `inventory_reservations.expires_at` is locked to `created_at + 24 hours`. A `BEFORE UPDATE` trigger forbids altering `expires_at` or reverting `'expired'`/`'released'`/`'converted'` back to `'held'`.
2. **No Silent Recreation**: Neither admins nor Cron jobs may silently extend or recreate an expired reservation.
3. **Atomic Concurrency Lock & Multi-Stock Calculation**: `create_order_with_reservation`, `verify_payment`, `release_expired_reservations`, and `update_product_stock` all acquire `SELECT ... FOR UPDATE` on `products` in canonical `product_id` order. Availability checks enforce `requested_quantity <= (products.stock_quantity - SUM(active unexpired held quantity))` (where `products.stock_quantity` is physical on-hand stock, decremented only on verified sale) alongside partial unique index `uq_one_active_hold_per_one_of_one`—preventing concurrent overselling on both one-of-one thrift and multi-stock ready-to-wear items.

### 1.5 Mandatory Rule: Owner-Only Discretion, 24h Deadline, Evidence, Item Scoping & Post-Return Stock Control
1. **Explicit Distinction Between Claim Types**: `thrift_return_requests` separates ordinary `change_of_mind` / `general_exchange` requests from `significantly_different_from_description` (`misdescribed_item`) complaints.
2. **Item-Level Integrity**: Exchanges and misdescribed-item complaints require `order_item_id NOT NULL` validated via composite `FOREIGN KEY (order_item_id, order_id) REFERENCES order_items(id, order_id)`.
3. **No Automatic Approvals**: Customer submission inserts `status = 'submitted'`, `approved_amount_minor IS NULL`, `decided_by_admin_id IS NULL`, and `decided_at IS NULL`.
4. **Mandatory Photographic Evidence**: Exchange and misdescribed-item requests require >=1 validated image (`jpeg`, `png`, `webp`) in `thrift_return_evidence` (`CHECK (... OR evidence_count >= 1)`).
5. **24-Hour Window & Original Listing Snapshot**: Checked against `COALESCE(deliveries.delivered_at, deliveries.collected_at) + 24 hours` (`is_late_submission` flagged); binds immutable `original_product_id` and `original_listing_snapshot` on creation.
6. **Order-Owner & Admin-Only Evidence Access**: Only the order owner (`orders.customer_id = auth.uid()` or verified guest session) and `public.is_admin()` may obtain short-TTL signed URLs for `return-evidence`.
7. **Admin-Only Decisions & Manual Post-Return Stock Inspection**: Only `public.is_admin()` records resolutions (`decide_thrift_return_request`). Returned one-of-one thrift garments are **never auto-reactivated** (`status = 'active'`) and require manual admin inspection in `/admin/products` + `admin_audit_logs`.

### 1.6 Mandatory Rule: Guest Session Security & Lost-Link OTP Recovery
1. **Hashed Portal Tokens**: 256-bit CSPRNG token stored exclusively as SHA-256 `token_hash` in `order_access_tokens` (`scope IN ('order_portal', 'agreement_review')`). Immediate access link shown once post-checkout (+ email copy if supplied & provider enabled); permanent tokens are **never** placed in `wa.me` URLs.
2. **Signed `HttpOnly` Cookie Exchange**: `/api/orders/access` and `/agreements/review/[token]` exchange the raw token for an HMAC-SHA256 cookie signed with `GUEST_SESSION_SECRET` (`crypto.timingSafeEqual` verified), using `HttpOnly`, `Secure` (production), `SameSite=Lax`, `Path=/`, and bounded expiry—removing raw secrets from browser URLs and `Referer` headers.
3. **Database Revocation Enforcement**: Every guest endpoint checks **both** HMAC cookie signature/expiry AND `order_access_tokens` (`revoked_at IS NULL AND expires_at > now()`).
4. **Lost-Link OTP Recovery (`/orders/recover`)**:
   - Guest supplies `order_number` + registered WhatsApp number; server never leaks private order fields prior to verification.
   - `order_recovery_challenges` stores SHA-256 `whatsapp_number_hash` + SHA-256 `otp_hash` with a 10-minute TTL, `attempt_count <= 5` lockout, and single-use `consumed_at` timestamp (delivered via approved WhatsApp/OTP provider—not yet selected).
   - Successful verification atomically sets `consumed_at`, rotates/revokes prior compromised tokens if requested, issues a fresh `order_access_tokens` + `HttpOnly` cookie, and protects against OTP replay.

---

## 2. Proposed RLS Policies for Every Table

`ALTER TABLE <table_name> ENABLE ROW LEVEL SECURITY;` is mandatory on all tables in `public`:

| Table | `SELECT` | `INSERT` | `UPDATE` | `DELETE` |
| :--- | :--- | :--- | :--- | :--- |
| **`profiles`** | `id = auth.uid() OR public.is_admin()` | `id = auth.uid() AND role = 'customer'` | `id = auth.uid()` (role immutable) OR `public.is_admin()` | `service_role` only |
| **`customer_measurements`** | `customer_id = auth.uid() OR public.is_admin()` | `customer_id = auth.uid()` | `customer_id = auth.uid()` | `customer_id = auth.uid()` |
| **`categories`** | `is_active = true OR public.is_admin()` | `public.is_admin()` | `public.is_admin()` | `public.is_admin()` |
| **`products`** | `status IN ('active', 'reserved') OR public.is_admin()` | `public.is_admin()` | `public.is_admin()` | `public.is_admin()` |
| **`product_images`** | Parent product visible OR `public.is_admin()` | `public.is_admin()` | `public.is_admin()` | `public.is_admin()` |
| **`orders`** | `customer_id = auth.uid() OR public.is_admin()` *(guest via verified server session)* | Server/RPC only (`anon`/`authenticated` direct insert denied) | `public.is_admin()` *(or validated server endpoint updating `notification_preference` only)* | Denied |
| **`order_items`** | Parent `orders` visible OR `public.is_admin()` | Server/RPC only | Denied | Denied |
| **`inventory_reservations`** | `public.is_admin()` | Server/RPC only | System/RPC only (`release_expired_reservations`, `verify_payment`, or cancellation — `expires_at` immutable) | Denied |
| **`order_access_tokens`** | Denied to browser clients (`service_role` only) | Server only | Server only | Denied |
| **`order_recovery_challenges`** | Denied to browser clients (`service_role` only) | Server only | Server only | Denied |
| **`custom_requests`** | `customer_id = auth.uid() OR public.is_admin()` | `customer_id = auth.uid()` via validated server route | `public.is_admin()` *(or owner updating `notification_preference` via validated server route; `in_production` blocked by DB `CHECK` until 100% verified)* | Denied |
| **`custom_request_attachments`** | Parent owned by `auth.uid()` OR `public.is_admin()` | Validated server route for owner (`auth.uid()`) | Denied | `public.is_admin()` |
| **`agreements`** | Parent owned by `auth.uid()` OR `public.is_admin()` | `public.is_admin()` | `public.is_admin()` (or confirmation RPC) | Denied |
| **`agreement_versions`** | Parent visible to `auth.uid()` OR `public.is_admin()` | `public.is_admin()` (`created_by_admin_id = auth.uid()`) | Server confirmation RPC only (terms frozen by trigger) | Denied |
| **`payment_schedule_items`** | Parent visible to `auth.uid()` OR `public.is_admin()` | `public.is_admin()` (coupled with `agreement_versions`) | Denied (immutable) | Denied |
| **`payments`** | Parent owned by `auth.uid()` OR `public.is_admin()` | Server route (`claimed`/`proof_submitted`) OR `public.is_admin()` | **`public.is_admin()` ONLY** | Denied |
| **`deliveries`** | Parent owned by `auth.uid()` OR `public.is_admin()` | `public.is_admin()` | `public.is_admin()` | Denied |
| **`thrift_return_requests`** | Parent owned by `auth.uid()` OR `public.is_admin()` *(guest via verified server session)* | `submit_thrift_return_request` only | **`public.is_admin()` ONLY** (`decide_thrift_return_request`) | Denied |
| **`thrift_return_evidence`** | Parent owned by `auth.uid()` OR `public.is_admin()` *(guest via verified server session)* | `submit_thrift_return_request` only | Denied (immutable evidence) | `public.is_admin()` only |
| **`communication_logs`** | `public.is_admin()` OR (owned by `auth.uid()` AND `channel <> 'internal_note'`) | `public.is_admin()` / server logger | Denied (append-only) | Denied |
| **`notification_logs`** | `public.is_admin()` OR parent owned by `auth.uid()` *(non-internal summary)* | Server/Cron logger only | Server/Cron status updates only | Denied |
| **`admin_audit_logs`** | `public.is_admin()` | Server/trigger only | Denied | Denied |

---

## 3. Supabase Storage Architecture (Consistent Signed-URL Private Model)

All four private buckets (`custom-references`, `payment-proofs`, `return-evidence`, `pattern-deliverables`) **disable direct client `anon` and `authenticated` `SELECT` / `INSERT` / `UPDATE` / `DELETE` Storage RLS access** (retaining `service_role` + `public.is_admin()` management). Every private upload and download flows exclusively through `POST /api/uploads/sign` (`import "server-only"`), which validates auth or HMAC-signed guest cookie + DB `order_access_tokens`, parent ownership, MIME allowlist, and file size before issuing 5–15 minute signed URLs—preventing path guessing and guest/auth RLS mismatches.

| Bucket | Visibility | Canonical Object Path Convention | Read (`SELECT`) | Write / Delete |
| :--- | :--- | :--- | :--- | :--- |
| **`product-media`** | **Public** | `products/<product_id>/<uuid>.<ext>` | Public read (`bucket_id = 'product-media'`) | `public.is_admin()` only |
| **`custom-references`** | **Private** | `custom-requests/<customer_id>/<custom_request_id>/<uuid>.<ext>` | Server-issued short-TTL signed URL for request owner or `public.is_admin()` | Server-issued signed upload URL for owner (`jpeg/png/webp`, max 5 MB) or `public.is_admin()` |
| **`payment-proofs`** | **Private** | `orders/<order_id>/payments/<uuid>.<ext>` or `custom-requests/<custom_request_id>/payments/<uuid>.<ext>` | Server-issued short-TTL signed URL for verified owner/guest session or `public.is_admin()` | Server-issued signed upload URL (`jpeg/png/webp/pdf`, max 5 MB) for owner/guest session or `public.is_admin()` |
| **`return-evidence`** | **Private** | `orders/<order_id>/returns/<uuid>.<ext>` | Server-issued short-TTL signed URL for order owner/guest session or `public.is_admin()` | Server-issued signed upload URL (`jpeg/png/webp`, max 5 MB) for order owner/guest session; `DELETE` `public.is_admin()` only |
| **`pattern-deliverables`** | **Private** | `custom-requests/<customer_id>/<custom_request_id>/deliverables/<uuid>.<ext>` | Server-issued short-TTL signed URL for owner (after 100% payment verification & delivery) or `public.is_admin()` | `public.is_admin()` only |

---

## 4. Protection of Private Measurements, Addresses, Bank Details & Environment Variables

1. **Zero PII or Tokens in WhatsApp URLs**: `buildWhatsAppHandoffUrl()` must **never** include customer body measurements (`measurements_in`), residential delivery addresses (`delivery_address`), private email addresses, `order_access_tokens`, or raw URLs containing secrets.
2. **Notification Contact Validation & Privacy (`orders`, `custom_requests`, `profiles`)**:
   - Active `notification_preference` selection (`whatsapp_only` | `email_only` | `both` — no default) is validated server-side via Zod AND inside PostgreSQL on both `orders` and `custom_requests` (`create_custom_request(...)` locking `profiles` `FOR UPDATE` + `BEFORE INSERT OR UPDATE` triggers on `custom_requests` and `profiles`, blocking clearing `email`/`whatsapp_number` while open requests require that channel).
   - Contact details on `orders` and `profiles` remain protected by owner/admin RLS (`customer_id = auth.uid() OR public.is_admin()`, or verified guest session).
3. **Post-Confirmation Bank Details**: Merchant bank transfer details are exposed on the website only after `agreement_confirmed` and are never committed in plaintext source files or docs.
4. **Centralized Environment Variable Inventory (`.env.example`)**:

| Variable | Exposure | Required | Purpose |
| :--- | :--- | :--- | :--- |
| `NEXT_PUBLIC_SUPABASE_URL` | **Public** | Yes | Independently owned Supabase project URL |
| `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` | **Public** | Yes | Supabase public publishable key subject to PostgreSQL RLS |
| `NEXT_PUBLIC_WHATSAPP_BUSINESS_NUMBER` | **Public** | Yes | Digits-only E.164 WhatsApp Business number for `wa.me` links |
| `NEXT_PUBLIC_APP_URL` | **Public** | Yes | Canonical HTTPS Vercel URL for PKCE auth callbacks & portal links |
| `SUPABASE_SECRET_KEY` | **Server-Only** (`import "server-only"`) | Yes | Privileged Supabase server secret key (`service_role`); never in `NEXT_PUBLIC_*`, client bundles, or Git |
| `CRON_SECRET` | **Server-Only** | Yes (Vercel) | Bearer secret protecting `/api/internal/cron/release-reservations` |
| `GUEST_SESSION_SECRET` | **Server-Only** | Yes | 256-bit HMAC-SHA256 secret signing `HttpOnly` guest cookies |
| `WHATSAPP_CLOUD_API_TOKEN` *(Future)* | **Server-Only** | Optional / Deferred | Automated WhatsApp Cloud API notifications & OTPs once provider selected |
| `EMAIL_PROVIDER_API_KEY` *(Future)* | **Server-Only** | Optional / Deferred | Transactional email alerts & guest portal emails once provider selected |
