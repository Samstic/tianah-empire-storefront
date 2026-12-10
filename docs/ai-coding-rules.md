# TIANAH EMPIRE — AI Coding and Engineering Rules

> **Document Status**: Phase 1 Reconciled Engineering Governance Rules (Awaiting Formal Owner Approval).  
> **Master Specification**: Synchronized with `TIANAH_EMPIRE_ARCHITECTURE.md` (Single Source of Truth).  
> **Applies To**: All human and AI-assisted development in `Samstic/tianah-empire-storefront`.

---

## 1. Coding Conventions

1. **Strict TypeScript**: `tsconfig.json` must enable `strict: true` and `noUncheckedIndexedAccess: true`. Never use `any`, `@ts-ignore`, or unvalidated casts on request data.
2. **Server-First Next.js**: Use React Server Components by default; limit `"use client"` to interactive leaf components.
3. **Domain Separation**: Pure state machines, NGN currency math, agreement calculations, and WhatsApp URL builders belong in `src/lib/domain/*` and `src/lib/validators/*`, never inside UI components. `(storefront)` routes/components must never import `(admin)` modules or `src/lib/supabase/admin.ts`.
4. **Tailwind CSS Discipline**: Style exclusively with Tailwind utility classes and tokens in `src/app/globals.css`.
5. **NGN Integer Minor Units**: All financial math uses integer kobo (`*_minor`) with `currency = 'NGN'`. Never use floating-point numbers for prices or quotes, and never invent prices or delivery charges in code.
6. **Inches for Custom Measurements**: Custom fashion measurement schemas and forms must enforce inches (`in`).
7. **Uniform Server & DB Notification Validation (No Default)**: Forms, Zod validators, and PostgreSQL triggers/RPCs for `notification_preference` (`whatsapp_only` | `email_only` | `both`) on **both** `orders` and `custom_requests`/`profiles` must enforce an active choice with **no pre-selected default** (`whatsapp_only` requires valid E.164 WhatsApp; `email_only` requires valid email; `both` requires both). Never trust frontend-only notification validation.

---

## 2. Security & Privacy Restrictions

1. **Role Immutability & Strict Bootstrap Execution Privileges**: Never allow client updates to `profiles.role`. Enforce role immutability via `prevent_role_escalation` trigger, RLS `WITH CHECK`, and server-side admin verification. Define `bootstrap_initial_admin()` with `SECURITY DEFINER`, `SET search_path = pg_catalog, public, auth`, and **explicitly revoke `EXECUTE` from `PUBLIC`, `anon`, and `authenticated`**, granting execution **only to `service_role`**. Never allow public or authenticated browser clients to execute initial admin bootstrap; require verified email `seyontovisode2@gmail.com`, zero existing admins, single-transaction advisory locking, and `admin_audit_logs` auditing, using `grant_admin_role()` for subsequent admins.
2. **Only Authorized Admins Verify Payments**: Never auto-mark orders paid, never treat customer payment claims/proofs as verified payments, and restrict `payments.status = 'verified'` strictly to `public.is_admin()`. Admins attaching WhatsApp evidence must record `recorded_by_admin_id`.
3. **Thrift 100% 24-Hour Payment Gate (Delivery & Pickup)**: Enforce **100% of `agreed_total_minor` manually verified within the 24-hour reservation window** for **every** thrift order (delivery and studio pickup). Never implement pay-on-pickup, pay-on-delivery, or partial-payment exceptions for thrift orders, and block dispatch and studio pickup handover until verified.
4. **Post-Confirmation Bank Details**: Display website bank transfer details **only after** `agreement_confirmed` (and hide them if expired). Never hardcode bank account numbers or credentials in source code, seeds, or documentation.
5. **Guest Session Cookies, Revocation & Lost-Link OTP Recovery**: Never store unhashed tokens in DB (`order_access_tokens` stores SHA-256 only). Exchange raw guest links into HMAC-SHA256 `HttpOnly`, `Secure`, `SameSite=Lax` cookies signed with `GUEST_SESSION_SECRET`, validate DB `revoked_at IS NULL AND expires_at > now()` on every request, enforce `order_recovery_challenges` (single-use `consumed_at`, 10m TTL, max 5 attempts), and never expose private order data prior to OTP verification.
6. **WhatsApp URL Privacy**: `buildWhatsAppHandoffUrl()` must **never** place customer measurements, residential addresses, email addresses, payment proofs, or permanent security tokens/raw portal URLs into `wa.me` query strings.
7. **Secret & Signed-URL Storage Protection**: Never expose `SUPABASE_SERVICE_ROLE_KEY`, `CRON_SECRET`, `GUEST_SESSION_SECRET`, or future provider API keys in client bundles, `NEXT_PUBLIC_*`, logs, or Git. Privileged helpers must begin with `import "server-only";`. Disable direct client Storage RLS on all 4 private buckets and serve uploads/downloads solely via validated short-TTL signed URLs (`POST /api/uploads/sign`).
8. **Product-Level Concurrency Locks & Multi-Stock Remaining Availability**: Never use a simple `stock_quantity >= qty` check without subtracting active, unexpired held reservations (`remaining_stock = stock_quantity - SUM(active unexpired held)`), and never bypass the `SELECT ... FOR UPDATE` product lock across any reservation or stock-changing RPC. Treat `products.stock_quantity` as physical on-hand sellable stock—never decrement it on hold creation or double-count it upon expiry/verification—while preserving `uq_one_active_hold_per_one_of_one` for one-of-one items.
9. **Strict 24-Hour Reservation Expiry**: Never implement code that pauses, extends, or silently recreates a 24-hour thrift reservation during WhatsApp conversations, pending quotes, pending customer replies, or unverified payment claims. Enforce expiry via `CRON_SECRET`-protected `/api/internal/cron/release-reservations` plus inline PostgreSQL checks across all unpaid/unverified stages.
10. **Custom Fashion 100% Payment Gate**: Keep custom fashion payment arrangements (`full_upfront`, `deposit_and_balance`, `instalments`) isolated from thrift orders, track schedule/balance/deadlines, keep `in_production` blocked until 100% verified, and transition active `in_production` requests back to `payment_pending` if a confirmed amendment raises the total above verified payments.
11. **Thrift No-Refund Default, 24h Item-Level Returns, Separate Misdescribed Policy & Manual Post-Return Inspection**: Display policies pre-order (`returns_policy_acknowledged_at`); separate `significantly_different_from_description` (`misdescribed_item`) from ordinary `change_of_mind`; require same-order `order_item_id` (composite FK) and >=1 photo in `return-evidence` before exchange/misdescribed submission; flag >24h submissions (`is_late_submission`); preserve `original_product_id` + `original_listing_snapshot`; restrict evidence access strictly to order owner and admins; allow only `public.is_admin()` to decide returns/complaints; **never auto-reactivate returned one-of-one thrift garments** (require manual admin inspection in `/admin/products`); and never invent statutory/legal exceptions (flag for legal review).

---

## 3. Independent Supabase Ownership Requirements

1. TIANAH EMPIRE independently owns and controls its Supabase project.
2. Never substitute Firebase, Google AI Studio Cloud SQL, local JSON/SQLite stores, or a separate custom backend server.
3. All database changes must flow through `supabase/migrations/` and regenerate `src/types/database.ts`.

---

## 4. Git Workflow & Pre-Merge Verification

1. **Branching & Commits**: Keep `main` protected. Use scoped branches (`feat/*`, `fix/*`, `docs/*`, `chore/*`) with Conventional Commits (`feat:`, `fix:`, `docs:`, `chore:`, `refactor:`, `test:`).
2. **GitHub Changes Must Be Verified Before Merging**:
   - Every PR/change targeting `Samstic/tianah-empire-storefront` must be reviewed and verified prior to merge.
   - Verify no secrets (`.env.local`, `SUPABASE_SERVICE_ROLE_KEY`, `CRON_SECRET`, `GUEST_SESSION_SECRET`) or temporary container artifacts are staged.
   - Verify `npx tsc --noEmit`, `npm run lint`, and `npm run build` pass.
   - Verify any schema change includes coupled RLS policies, immutable `agreement_versions` protections where applicable, rollback instructions, and updated `src/types/database.ts`.
   - Because AI Studio containers may lack local `.git` metadata, exported/synced code must be explicitly diff-checked on GitHub before merging into `main`.

---

## 5. Testing Requirements *(Implementation Acceptance Tests — Not Yet Executed)*

Before marking any feature ready for merge:
1. **Static Verification**: `npx tsc --noEmit`, `npm run lint`, and `npm run build` pass with zero errors.
2. **Domain Unit Tests**: Verify state-machine guards (thrift 100% 24h payment gate banning pay-on-pickup/delivery/partials; custom 100% production gate; bank details hidden until `agreement_confirmed`), NGN minor-unit math, agreement version immutability, uniform active `notification_preference` validation across `orders` and `custom_requests` (no default; valid WhatsApp/email enforcement), and `wa.me` sanitization (zero PII/tokens).
3. **Security, Bootstrap & Access-Control Verification**:
   - Verify RLS isolation across `anon`, `customer`, and `admin`.
   - Verify `anon` and `authenticated` browser calls to `bootstrap_initial_admin()` are rejected at PostgreSQL permissions level (`REVOKE ALL ... FROM PUBLIC, anon, authenticated`), while `service_role` promotes only verified `seyontovisode2@gmail.com` once when zero admins exist and writes `admin.bootstrapped`.
   - Verify `custom_requests` and `orders` reject missing/invalid email (`email_only`/`both`) or WhatsApp (`whatsapp_only`/`both`), and `profiles` blocks clearing required channels during active custom requests.
   - Verify HMAC-SHA256 `HttpOnly` guest cookies enforce DB `revoked_at` / `expires_at` checks, `/orders/recover` enforces single-use `consumed_at` + 5-attempt lockout, and no private order details leak prior to WhatsApp OTP verification.
   - Verify direct client Storage access to private buckets is denied and `POST /api/uploads/sign` rejects non-owners and non-allowed MIME types/sizes.
4. **Concurrency & Inventory Allocation Scenarios**:
   - Two simultaneous requests for 3 units when `stock_quantity = 5` → one succeeds (`remaining_stock = 2`), second fails (`409 Conflict`).
   - Two simultaneous requests for the final available unit (one-of-one or multi-stock) → one succeeds, second fails.
   - Reservation expiring while another customer requests the released quantity → expired hold excluded/released cleanly without double-counting `stock_quantity`; new request succeeds.
   - Attempting to reserve more units than `remaining_stock` → rejected atomically.
   - Multiple concurrent reservations collectively equalling available stock (`stock_quantity`) → all succeed sequentially under `FOR UPDATE`, next request fails (`remaining_stock = 0`).
5. **Expiry, Custom Gate & Return/Complaint Verification**:
   - Verify `release_expired_reservations()` expires unpaid/unverified thrift orders across all stages at 24h without extensions (even if a payment claim was submitted), restores availability, and blocks dispatch/pickup/late claims.
   - Verify partial deposit/instalment verification updates `outstanding_balance_minor` and `'partially_verified'` while keeping custom `in_production` blocked until 100% (`'fully_verified'`, balance `0`), and verify post-production price-increasing amendments return status to `'payment_pending'`.
   - Verify `thrift_return_requests` requires valid same-order `order_item_id`, blocks incomplete exchanges/misdescribed complaints lacking >=1 photo, flags >24h late submissions against `delivered_at`/`collected_at`, preserves `original_listing_snapshot`, blocks non-admin decisions, and never auto-reactivates returned thrift stock.

---

## 6. Rules Against Unnecessary Rewrites & Fabricated Functionality

1. **No Unnecessary Rewrites**: Do not refactor working modules, alter approved route paths, or swap technologies without explicit approval.
2. **No Silently Altered Policies or Misrepresented Status**: Never silently change approved business policies, and **never** mark proposed or unimplemented features/tests as implemented until verified on disk.
3. **No Fabricated Data or Credentials**: Never invent sample thrift products, customer profiles, orders, quotes, bank account numbers, or testimonials in application code, seeds, or documentation.
4. **No Invented External Vendors**: Never silently install or assume unapproved email or WhatsApp/OTP providers before owner selection; use `notification_logs` (`skipped_no_provider`) cleanly when automated providers are unconfigured.
5. **No Fake Operational Flows**: Never implement `setTimeout` "success" stubs, fake WhatsApp "sent" indicators, fake email delivery claims, fake automated payment confirmations, or non-persistent admin controls.
6. **No Unapproved Dependencies**: Do not install packages or modify `package.json` without approval.
