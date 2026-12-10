# TIANAH EMPIRE — Phase 1 Documentation Reconciliation Report

> **Project**: TIANAH EMPIRE (`Samstic/tianah-empire-storefront`)  
> **Current Phase**: Phase 1 — Architecture & Technical Foundation Review  
> **Phase 2 Status**: **Blocked** pending formal Phase 1 owner approval (zero application code, dependencies, or SQL migrations created)  
> **Master Specification**: `TIANAH_EMPIRE_ARCHITECTURE.md`

---

## 1. Files Successfully Updated

All 6 core architecture and specification files were updated in place and verified on disk:

1. `/TIANAH_EMPIRE_ARCHITECTURE.md` *(Master Source of Truth)*
2. `/docs/architecture.md`
3. `/docs/database-schema.md`
4. `/docs/security-and-rls.md`
5. `/docs/workflows-and-migrations.md`
6. `/docs/ai-coding-rules.md`

---

## 2. Exact Sections Changed in Each File

| File | Sections Updated | Summary of Changes |
| :--- | :--- | :--- |
| **`/TIANAH_EMPIRE_ARCHITECTURE.md`** | Header; `Section 1.2`; `Section 3.2–3.3`; `Section 4`; `Section 6.2–6.4`; `Section 7.1.1`; `Section 7.2–7.4`; `Section 8.2–8.5`; `Section 10`; `Section 11`; `Section 12` | Incorporated Confirmed Owner Decisions 1–4, Guest Session Security, Multi-Item Return Integrity (`order_item_id`), Returned Garment Inspection Lifecycle, Consistent Signed-URL Storage (`C-3`), Complete Env Inventory (`C-4`), Protected Initial Admin Bootstrap (`seyontovisode2@gmail.com` / `C-5`), and corrected Phase 1 roadmap alignment. |
| **`/docs/architecture.md`** | Header; `Sections 1–4`; `Section 5.1–5.8` | Synced stack/folder structure (`vercel.json`, `/orders/recover`, `/api/orders/access`, `/api/orders/recover`, `/api/notifications/preference`, `/api/internal/cron/release-reservations`), Decisions 1–4, 100% 24h thrift payment gate, post-confirmation bank details, active notification preference with no default, manual post-return garment inspection, and unselected automated providers. |
| **`/docs/database-schema.md`** | `Sections 1–2`; `Section 3.1–3.7`; `Section 4` | Replaced `agreement_access_tokens` with `order_access_tokens` + `order_recovery_challenges` (`C-1`); renamed `measurements` → `measurements_in`; added `notification_preference` (no SQL default) & `notification_logs`; scoped `inventory_reservations` partial unique index via `is_one_of_one = true` (`C-2`); updated `payments.method` (`bank_transfer` \| `manual_studio_prepayment`), `recorded_by_admin_id`, and `payment_type = 'full'` for thrift; added `deliveries.status = 'collected'` + timestamps; added `order_item_id` composite FK on `thrift_return_requests` & `payment_schedule_items`; documented `bootstrap_initial_admin` & updated RPCs. |
| **`/docs/security-and-rls.md`** | `Section 1` & `1.1–1.6`; `Section 2`; `Section 3`; `Section 4` | Documented `seyontovisode2@gmail.com` `bootstrap_initial_admin()` (`C-5`), 100% 24h thrift payment gate & bank-detail visibility guard, HMAC-SHA256 `HttpOnly` guest cookies + DB revocation + OTP recovery security (`Section 1.6`), synced 22-table RLS matrix (`Section 2`), replaced conflicting `(storage.foldername(name))[1]` rules with server-signed URL model (`C-3`), and added complete Env Inventory (`C-4`). |
| **`/docs/workflows-and-migrations.md`** | `Sections 1–9` | Documented manual post-return thrift garment lifecycle (never auto-reactivated), Vercel Cron (`CRON_SECRET`) + inline DB 24h expiry across all unpaid stages, guest portal + OTP recovery, 100% 24h thrift payment rule for delivery & pickup, post-confirmation bank details, post-production custom amendment `payment_pending` pause, item-level 24h returns/misdescribed policy, `notification_logs` boundary, and 8-step migration ordering. |
| **`/docs/ai-coding-rules.md`** | `Sections 1–6` | Added rules enforcing active `notification_preference` (no default), zero hardcoded bank details or invented OTP/email/WhatsApp providers, 100% 24h thrift payment gate, `GUEST_SESSION_SECRET` cookie & `order_access_tokens` DB revocation validation, signed-URL-only private Storage, `bootstrap_initial_admin()`, no auto-reactivation of returned thrift garments, and expanded Section 5 security/concurrency test criteria. |

---

## 3. Confirmed Decisions Incorporated

### Newly Confirmed Owner Decisions (1–4)
1. **Decision 1 — Guest Order Access & Lost-Link Recovery (Option A)**:
   - Guests receive an immediate post-checkout order portal link on-screen (plus email copy if supplied and an email provider is configured).
   - Lost links are recovered at `/orders/recover` (`POST /api/orders/recover`) by providing `order_number` + one-time verification of the registered WhatsApp number (`order_recovery_challenges`: SHA-256 `whatsapp_number_hash` + `otp_hash`, 10-minute TTL, `attempt_count <= 5` lockout, single-use `consumed_at`).
   - Permanent tokens are never transmitted inside WhatsApp URLs, and private order data is withheld prior to WhatsApp ownership verification.
2. **Decision 2 — Thrift Order Payment Timing (Delivery & Pickup)**:
   - Every thrift order (both courier delivery and studio pickup) requires **100% of the agreed total** (including agreed delivery fee) received and manually verified by an authorized administrator **within the 24-hour reservation window**.
   - Courier dispatch and studio pickup handover are strictly prohibited until payment is verified (`deliveries` transitions blocked until verified).
   - **Pay-on-pickup, pay-on-delivery, and partial-payment exceptions are NOT permitted** (`payments.method IN ('bank_transfer', 'manual_studio_prepayment')`, `CHECK (order_id IS NULL OR payment_type = 'full')`).
   - Active WhatsApp negotiations, pending quotes, customer replies, and payment claims/receipts never pause, extend, or reset the 24-hour timer.
   - Custom fashion payment policy (deposits, instalments, or full upfront with 100% verification before `in_production`) remains cleanly separated.
3. **Decision 3 — Bank Transfer Details & Payment Receipts (Option A)**:
   - Website bank transfer details are displayed **only after** `agreement_confirmed` (never prior to confirmation and hidden if expired; never hardcoded in source code or docs).
   - Customers upload receipts via `/orders/[orderNumber]` into private `payment-proofs`; authorized admins may also record/upload payment evidence received via WhatsApp (`payments.recorded_by_admin_id`). Customer claims/receipts never auto-mark orders paid.
4. **Decision 4 — Customer Notification Preferences**:
   - Customers must actively select `whatsapp_only`, `email_only`, or `both` with **NO pre-selected default** in SQL or UI (editable later via `/account` or `/orders/[orderNumber]`); choosing `email_only` or `both` requires an email address on record (`CHECK (notification_preference = 'whatsapp_only' OR customer_email IS NOT NULL)`).
   - Preferences and external delivery failures never alter order validity, 24-hour expiry, payment deadlines, or return windows; the website portal remains authoritative.
   - Manual `wa.me` deep links are explicitly separated from deferred automated outbound WhatsApp Cloud API (incl. OTPs) and transactional email providers, with dispatch attempts tracked via `notification_logs` (`queued` | `sent_to_provider` | `failed` | `skipped_no_provider`).

### Baseline Confirmed Decisions Preserved
- **Brand, Stack & Ownership**: TIANAH EMPIRE (`Samstic/tianah-empire-storefront`), Next.js App Router + TypeScript (`strict: true`) + Tailwind CSS (`@import "tailwindcss";`), Vercel hosting + Vercel Cron, independently owned Supabase (PostgreSQL, Auth, Storage, RLS), NGN currency only (integer kobo `*_minor`), inches-only (`in`) custom measurements, women's fashion services (thrift clothing, custom dressmaking, digital/physical pattern drafting).
- **WhatsApp Privacy & Authority**: WhatsApp Business is the human negotiation channel; `wa.me` links carry non-sensitive IDs/summaries only (never measurements, addresses, or tokens); only website agreements & admin-verified payments are binding.
- **Returns, Exchanges & Misdescribed Items**: Strict no-refund default (voluntary owner exception only), 24h item-level discretionary exchange window with mandatory photos (`return-evidence`), separate `significantly_different_from_description` (`misdescribed_item`) policy with immutable original listing comparison, zero auto-approvals, off-website settlement, and statutory compliance flagged for legal review.

---

## 4. `C-1` through `C-5` Resolution Status

| Finding ID | Summary | Resolution Status & Documented Evidence |
| :--- | :--- | :--- |
| **`C-1`** | `agreement_access_tokens` vs. `order_access_tokens` & guest recovery mismatch | **Resolved**: Replaced `agreement_access_tokens` across all 6 files with `order_access_tokens` (`scope IN ('order_portal', 'agreement_review')`) + `order_recovery_challenges`. Zero references to `agreement_access_tokens` remain in `/docs/*.md`. |
| **`C-2`** | `inventory_reservations` partial unique index blocking multi-stock `ready_to_wear` items | **Resolved**: Added `is_one_of_one boolean NOT NULL` + `CHECK (NOT is_one_of_one OR quantity = 1)` and scoped partial unique index `uq_one_active_hold_per_one_of_one ON inventory_reservations (product_id) WHERE status = 'held' AND is_one_of_one = true` in `TIANAH_EMPIRE_ARCHITECTURE.md` and `docs/database-schema.md`, `docs/security-and-rls.md`, `docs/workflows-and-migrations.md`, and `docs/ai-coding-rules.md`. |
| **`C-3`** | Contradictory Storage RLS `(storage.foldername(name))[1] = auth.uid()` vs. guest signed URLs | **Resolved**: Eliminated `(storage.foldername(name))[1]` folder rules in `docs/security-and-rls.md` and standardized all 4 private buckets (`custom-references`, `payment-proofs`, `return-evidence`, `pattern-deliverables`) on direct client access denial + server-verified `POST /api/uploads/sign` short-TTL signed URLs matching `TIANAH_EMPIRE_ARCHITECTURE.md` §7.3. |
| **`C-4`** | Missing/scattered env var inventory (`CRON_SECRET`, `GUEST_SESSION_SECRET`, deferred provider keys) | **Resolved**: Documented unified env var inventory in `TIANAH_EMPIRE_ARCHITECTURE.md` §7.4 and `docs/security-and-rls.md` §4.3 (`NEXT_PUBLIC_*`, `SUPABASE_SERVICE_ROLE_KEY`, `CRON_SECRET`, `GUEST_SESSION_SECRET`, plus deferred unselected `WHATSAPP_CLOUD_API_TOKEN` & `EMAIL_PROVIDER_API_KEY`). |
| **`C-5`** | First-admin bootstrap ambiguity & serverless cron expiry mechanism | **Resolved**: Specified one-time, zero-admin-guarded, email-confirmation-checked `public.bootstrap_initial_admin()` for `seyontovisode2@gmail.com` (`admin_audit_logs` logged, self-locking) + `vercel.json` Cron (`CRON_SECRET`) paired with inline PostgreSQL `expires_at <= now()` checks across all 6 documents. |

---

## 5. Additional Specification Gaps Resolved

1. **Guest Session Cookie Security & Anti-Replay Protection**:
   - Raw token exchange at `/api/orders/access` and `/agreements/review/[token]` sets an HMAC-SHA256 signed `HttpOnly`, `Secure`, `SameSite=Lax` cookie (`GUEST_SESSION_SECRET`, `crypto.timingSafeEqual`).
   - Protected routes verify both cookie signature/expiry and DB `order_access_tokens` (`revoked_at IS NULL AND expires_at > now()`), while `/orders/recover` enforces 10-minute OTP TTL, 5-attempt lockout, and atomic `consumed_at` single-use stamping.
2. **Multi-Item Return Integrity (`order_item_id` Composite FK)**:
   - Added `UNIQUE (id, order_id)` on `order_items` and composite `FOREIGN KEY (order_item_id, order_id) REFERENCES order_items(id, order_id)` on `thrift_return_requests`.
   - Enforced `order_item_id NOT NULL` on all `general_exchange` and `significantly_different_from_description` (`exchange` | `misdescribed_item`) requests.
3. **Returned One-of-One Thrift Garment Lifecycle**:
   - Explicitly barred automatic reactivation (`status = 'active'`) when a return/exchange/refund is approved or completed.
   - Required physical garment inspection and manual admin selection in `/admin/products` (`Re-list` via `'draft'`, `Keep unavailable`, or `Archive` `'archived'`) recorded in `admin_audit_logs`.
4. **Additional Cross-Doc Schema Normalization**:
   - Unified `customer_measurements.measurements_in`, `orders.returns_policy_acknowledged_at NOT NULL`, `deliveries.status = 'collected'` + `collected_at`/`delivered_at` `CHECK` constraints, `payment_schedule_items` composite FK `(payment_schedule_item_id, agreement_version_id)`, and post-production custom amendment transition back to `payment_pending`.

---

## 6. Remaining Contradictions

- **None**. Cross-document verification (`grep` audit across `TIANAH_EMPIRE_ARCHITECTURE.md` and `/docs/*.md`) confirmed zero remaining stale terms (`agreement_access_tokens`, `cash_on_pickup`, `pos_on_pickup`, `foldername`, `uq_one_active_hold_per_product`) inside active specifications across `/docs/*.md` (only historical audit-summary lines in `TIANAH_EMPIRE_ARCHITECTURE.md` §5 reference replaced patterns), and full parity across all schema tables, policies, workflows, routes, env vars, and governance rules.

---

## 7. Remaining Owner Decisions

1. **Legal Compliance Review**: Formal legal review of the Thrift No-Refund Default, 24-Hour Discretionary Exchange, and 24-Hour Misdescribed-Item Policies against applicable consumer-protection and e-commerce statutes prior to launch (no statutory exceptions have been invented).

*(Confirmed Decisions 1–4 from the Phase 1 review are now closed.)*

---

## 8. Remaining Technical Implementation Dependencies

1. **Transactional Email Provider Selection** *(Unselected)*: Needed prior to Phase 4 for live dispatch of checkout access copies, lost-link emails, and `email_only` / `both` notification preferences (e.g., Resend, Postmark, or Supabase custom SMTP).
2. **WhatsApp Cloud API / OTP Provider Selection** *(Unselected)*: Needed prior to Phase 4 for automated outbound WhatsApp notifications and `/orders/recover` one-time verification code delivery.
3. **Merchant Bank Account Configuration Store**: Owner decision/configuration in Phase 2/5 on how verified TIANAH EMPIRE bank transfer details are stored (protected server env or admin settings record) so they appear post-agreement confirmation without hardcoding credentials in source code.

---

## 9. Files That Could Not Be Accessed or Updated

- **`/TIANAH_EMPIRE_PHASE_1_REVIEW.md`**: Intentionally left untouched as the historical pre-reconciliation audit snapshot.
- **`/README.md`, `/package.json`, `/server.mjs`**: Existing minimal workspace files; left untouched per Phase 1 documentation-only scope.
- **`.git/`, `.env*`, `supabase/`, `src/`, `vercel.json`**: Do not exist on disk yet because Phase 2 implementation has not started (and `.git` metadata is absent in the runtime container).

---

## 10. Phase 1 Formal Approval Readiness Assessment

- **Verdict**: **Ready for Formal Phase 1 Owner Approval**.
- All confirmed business policies, newly answered owner decisions (Decisions 1–4), technical audit fixes (`C-1` through `C-5`), guest session & OTP recovery security rules, private Storage signed-URL design, multi-item return constraints, and post-return garment inspection workflows are fully reconciled across `TIANAH_EMPIRE_ARCHITECTURE.md` and all five supporting files in `docs/`.
- **Phase 2 Implementation Gate**: Remains **blocked** until formal owner approval of this Phase 1 specification package (with vendor selections tracked as Phase 2/4 implementation dependencies and legal policy wording flagged for pre-launch legal review).
