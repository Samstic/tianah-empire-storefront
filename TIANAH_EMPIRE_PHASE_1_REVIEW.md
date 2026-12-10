# TIANAH EMPIRE — Phase 1 Architecture & Technical Foundation Review

> **Review Date**: 2026-12-10  
> **Project Phase**: Phase 1 — Architecture & Technical Foundation Review *(Phase 0 Completed; Phase 2 Blocked Until Formal Phase 1 Approval)*  
> **Reviewer Role**: Lead Software Architect & Technical Auditor  
> **Overall Verdict**: **Ready After Corrections** *(Requires resolving remaining owner decisions, syncing supporting `/docs/*.md` files with `TIANAH_EMPIRE_ARCHITECTURE.md`, and closing minor specification gaps before Phase 2 starts)*

---

## 1. Review Summary

This document presents an independent, evidence-based technical audit of **TIANAH EMPIRE** (`Samstic/tianah-empire-storefront`) at the close of **Phase 0** and prior to entering **Phase 2 (Implementation)**.

Across the workspace, **no application features, Next.js source files, TypeScript validators, Tailwind styles, Supabase migrations, RLS policies, or npm dependencies have been implemented yet**. The repository runtime currently consists solely of a zero-dependency Node.js HTTP placeholder (`server.mjs` + `package.json`), `README.md`, a reconciled master architecture document (`TIANAH_EMPIRE_ARCHITECTURE.md`), and five supporting domain documents under `docs/`.

Overall, `TIANAH_EMPIRE_ARCHITECTURE.md` establishes a cohesive, security-conscious WhatsApp-first architecture tailored to TIANAH EMPIRE's NGN currency, one-of-one thrift reservations, custom dressmaking, and pattern drafting services. However, a line-by-line audit comparing `TIANAH_EMPIRE_ARCHITECTURE.md` against `docs/*.md` and runtime constraints reveals **concrete cross-document contradictions**, **several database/storage specification gaps**, and **a small set of unresolved owner decisions** that must be closed before Phase 2 database and application implementation begins.

---

## 2. Files Inspected & Verification Scope

### 2.1 Inspected Workspace Files
| File Path | Size / Lines | Current State Verified on Disk |
| :--- | :--- | :--- |
| `README.md` | 3 lines (108 B) | Repo title and one-line brand description only. |
| `package.json` | 13 lines (262 B) | Minimal Node module manifest (`"type": "module"`); zero `dependencies` or `devDependencies`. |
| `server.mjs` | 68 lines (1,741 B) | Zero-dependency `node:http` placeholder serving static preparation HTML on port `3000` and `{"ok":true}` on `/health`. |
| `TIANAH_EMPIRE_ARCHITECTURE.md` | 626 lines (69,860 B) | Master Phase 1 reconciled architecture specification. |
| `docs/architecture.md` | 205 lines | Supporting application architecture & module boundary doc. |
| `docs/database-schema.md` | 469 lines | Supporting PostgreSQL schema & RPC doc. |
| `docs/security-and-rls.md` | 107 lines | Supporting RLS & Storage permissions doc. |
| `docs/workflows-and-migrations.md` | 165 lines | Supporting lifecycle & migration rules doc. |
| `docs/ai-coding-rules.md` | 73 lines | Supporting engineering & pre-merge governance doc. |

### 2.2 Unavailable / Unverified Items (Honest Boundary)
- **`.git` repository metadata**: Not present inside the runtime container; GitHub branch protection rules, remote PR checks, and commit history on `Samstic/tianah-empire-storefront` are **unverified**.
- **Supabase live project**: No `.env.local`, `.env.example`, `supabase/config.toml`, or `supabase/migrations/*.sql` files exist; live Supabase project credentials, auth settings, and Storage bucket state are **unverified**.
- **Vercel project configuration**: No `vercel.json` or deployment settings exist in the workspace yet; Vercel environment variables and Cron configuration are **planned, not implemented or verified**.
- **Application code & dependencies**: `src/`, `next.config.ts`, `tsconfig.json`, and `node_modules/` packages do **not** exist (`node_modules/` is empty). All application features described in the docs are **planned**, not implemented.

---

## 3. Confirmed Requirements Baseline

The following requirements are established from confirmed project decisions and verified in `TIANAH_EMPIRE_ARCHITECTURE.md`:

1. **Brand, Repo & Hosting**: **TIANAH EMPIRE** (`Samstic/tianah-empire-storefront`), Next.js App Router + TypeScript + Tailwind CSS, hosted on **Vercel**, developed in **Google AI Studio**, version-controlled on **GitHub**.
2. **Backend Ownership**: Independently owned **Supabase** project (PostgreSQL, Auth, Storage, RLS); zero secondary backends.
3. **Currency & Audience**: Women's fashion platform operating exclusively in **NGN** (`₦`, integer minor units / kobo).
4. **Services & Measurements**: Curated thrift clothing, custom dressmaking, and pattern drafting (**digital and physical** deliverables supported). All body measurements enforce **inches (`in`) only**.
5. **Account Boundaries**: Thrift checkout supports **guests and registered customers**; custom fashion requests require **registered customer accounts**.
6. **WhatsApp-First Coordination**: Website = storefront, customer portal, and authoritative record system; WhatsApp Business = primary human communication/negotiation channel. Opening WhatsApp never proves delivery or agreement. `wa.me` URLs carry safe identifying references only—never private measurements, addresses, payment evidence, or security tokens.
7. **24-Hour Thrift Reservations**: One-of-one inventory cannot be reserved/sold concurrently; unpaid holds expire automatically after **24 hours**; WhatsApp negotiations never pause or extend expiry. No in-app payment gateway at launch.
8. **Agreements & Custom Payment Gate**: Negotiated price, delivery/pickup method, delivery fee (quoted via WhatsApp, included in final total), expected date, and payment schedule are recorded on the website in versioned agreements and confirmed by the customer. Custom fashion supports case-by-case deposits, instalments, or full upfront payment, **but 100% of the agreed amount must be received and manually verified by an authorized admin before production begins**. Payment claims never auto-mark an order paid.
9. **Returns, Exchanges, Refunds & Misdescribed Items**: Strict **no-refund** default (voluntary owner exceptions only); discretionary exchanges submitted within **24 hours** of delivery/collection with clear defect photos (availability & condition dependent); **separate complaint category** for items significantly different from advertised descriptions (reported within 24 hours with clear photos, manually reviewed by owner against original listing & evidence, owner determines exchange or refund, zero auto-approvals, full audit record). Do not invent legal exceptions; flag legal compliance for review.
10. **Admin Security**: Initial admin email is `seyontovisode2@gmail.com`; public registration never grants admin privileges; first-admin bootstrap must be protected, server-side, and audited; service-role keys never reach client code; RLS protects every table and Storage bucket.

---

## 4. Architecture Audit

| Topic | Evidence in Documentation | Assessment & Findings |
| :--- | :--- | :--- |
| **Next.js App Router & TypeScript** | `TIANAH_EMPIRE_ARCHITECTURE.md` §§2, 3, 4, 9.2; `docs/architecture.md` §§2–3 | Sound RSC-first architecture, strict TypeScript (`strict: true`, `noUncheckedIndexedAccess: true`), Tailwind CSS (`@import "tailwindcss";`), Zod validation, and `lib/domain/*` isolation. |
| **Vercel Serverless + 24h Expiry** | `TIANAH_EMPIRE_ARCHITECTURE.md` §2.1 | Correctly identifies that Vercel serverless lacks persistent background daemons and pairs `vercel.json` Cron (`CRON_SECRET`) with inline PostgreSQL expiry checks. However, `docs/architecture.md` & `docs/workflows-and-migrations.md` do not mention Vercel Cron or `CRON_SECRET`. |
| **Environment Variable Spec** | `TIANAH_EMPIRE_ARCHITECTURE.md` §§2.1, 4, 7.1; `docs/security-and-rls.md` §4 | **Gap found**: `TIANAH_EMPIRE_ARCHITECTURE.md` introduces `CRON_SECRET` and `HttpOnly` signed guest cookies (`/api/orders/access`) without listing a complete `.env.example` inventory (notably omitting `GUEST_SESSION_SECRET` / cookie-signing secret and `CRON_SECRET` from a centralized env table). |
| **Route & Module Boundaries** | `TIANAH_EMPIRE_ARCHITECTURE.md` §§3.1–3.3 | Clean separation of `(storefront)`, `(admin)`, `/api/*`, `import "server-only"` on `admin.ts`, and zero client `localStorage` PII. |

---

## 5. Database and Relationship Audit

Inspecting `TIANAH_EMPIRE_ARCHITECTURE.md` (§6) alongside `docs/database-schema.md` (§§3–4) confirms strong relational foundations (integer kobo, exclusive parent arcs, append-only `agreement_versions`, `FOR UPDATE` locking), **but reveals concrete schema contradictions between the master spec and `docs/database-schema.md`**:

1. **Guest Access Token Table Name & Scope Contradiction**:
   - `TIANAH_EMPIRE_ARCHITECTURE.md` §6.3 specifies `order_access_tokens` (`scope IN ('order_portal', 'agreement_review')`) supporting guest order tracking, payment claims, agreement confirmation, and 24h return intake.
   - `docs/database-schema.md` §3.4 still defines `agreement_access_tokens` (`1 : 0..1`, agreement confirmation only), which would leave guest `/orders/[orderNumber]`, payment claims, and 24h return submissions unauthenticated or broken.
2. **One-of-One vs. Multi-Stock Partial Unique Index Conflict**:
   - `TIANAH_EMPIRE_ARCHITECTURE.md` §6.3 scopes `uq_one_active_hold_per_one_of_one` to `WHERE status = 'held' AND is_one_of_one = true`.
   - `docs/database-schema.md` §3.4 defines `uq_one_active_hold_per_product ON inventory_reservations (product_id) WHERE status = 'held'` without checking `is_one_of_one`, which would block two concurrent shoppers from reserving separate units of a multi-stock `ready_to_wear` item.
3. **Missing Composite Foreign Keys in `docs/database-schema.md`**:
   - `TIANAH_EMPIRE_ARCHITECTURE.md` §6.3 adds `UNIQUE (id, order_id)` on `order_items` and `UNIQUE (id, agreement_version_id)` on `payment_schedule_items`, enforcing composite FKs on `thrift_return_requests(order_item_id, order_id)` and `payments(payment_schedule_item_id, agreement_version_id)`, plus a trigger checking `payments.agreement_version_id` matches the parent order/request. `docs/database-schema.md` omits these composite constraints, leaving cross-order item/schedule spoofing possible at the SQL layer.
4. **Column & Nullability Mismatches Across Docs**:
   - `customer_measurements` measurement payload column is `measurements_in` in `TIANAH_EMPIRE_ARCHITECTURE.md` §6.3 vs. `measurements` in `docs/database-schema.md` §3.2.
   - `orders.returns_policy_acknowledged_at` is `NOT NULL` in `TIANAH_EMPIRE_ARCHITECTURE.md` §6.3 vs. `NULL` in `docs/database-schema.md` §3.4 (if `NULL`, pre-order policy acknowledgment isn't enforced in DB).
   - `orders.requested_fulfilment_preference` (`delivery` | `pickup`) exists in `TIANAH_EMPIRE_ARCHITECTURE.md` §6.3 but is absent from `docs/database-schema.md` §3.4 (even though customers choose pickup or delivery before WhatsApp quote).
   - `deliveries.status` includes `'collected'` + `collected_at IS NOT NULL` check in `TIANAH_EMPIRE_ARCHITECTURE.md` §6.3, whereas `docs/database-schema.md` §3.7 omits `'collected'` and has no `CHECK` requiring `delivered_at`/`collected_at` when marked delivered/collected.
5. **Re-Listing Returned Thrift Garments**:
   - Neither `TIANAH_EMPIRE_ARCHITECTURE.md` nor `docs/database-schema.md` explicitly specifies how a one-of-one thrift `products` row (`status = 'sold'`) transitions if an owner approves and physically completes a discretionary exchange or misdescribed-item return (e.g., whether an admin may manually re-activate/archive the returned item in `/admin/products` with audit logging).

---

## 6. Security and RLS Audit

1. **Privilege Escalation Prevention (`profiles.role`)**: Solid across both docs (`prevent_role_escalation` trigger, RLS `WITH CHECK`, signup trigger forcing `'customer'`, server-side `getUser()` + `profiles.role === 'admin'` gate).
2. **Initial Admin Bootstrap (`seyontovisode2@gmail.com`)**:
   - `TIANAH_EMPIRE_ARCHITECTURE.md` §6.4 defines `bootstrap_initial_admin()` guarded by `email = 'seyontovisode2@gmail.com'`, `email_confirmed_at IS NOT NULL`, zero existing admins, and `admin_audit_logs` insertion, plus audited `grant_admin_role()`.
   - **Gap in `docs/security-and-rls.md`**: Does not yet document `bootstrap_initial_admin()`, `grant_admin_role()`, or the `seyontovisode2@gmail.com` bootstrap lock rule.
3. **Storage RLS Folder Index Bug**:
   - `docs/security-and-rls.md` §3 specifies `(storage.foldername(name))[1] = auth.uid()::text` for `custom-references` and refers to owner folders on `payment-proofs`.
   - `TIANAH_EMPIRE_ARCHITECTURE.md` §7.3 changes the path convention to `custom-requests/<customer_id>/<req_id>/<file>`—making `<customer_id>` segment **`[2]`**, not `[1]`, and changes `payment-proofs` / `return-evidence` to `orders/<order_id>/...` (since guest orders have `auth.uid() IS NULL`). Direct SQL Storage RLS policies must match the exact chosen path index (`[2]` or server-signed URLs with direct client bucket access disabled) or uploads/reads will fail in Supabase.
4. **Payment Verification & Evidence Isolation**: Both specs enforce `public.is_admin()` as sole verifier, separate `claimed`/`proof_submitted` from `verified`, block non-admin return decisions, and isolate `return-evidence` to order-owning customer/guest session + admins.
5. **Guest Session Cookie Secret & Expiry**: `TIANAH_EMPIRE_ARCHITECTURE.md` introduces `HttpOnly` cookie exchange at `/api/orders/access` but does not specify cookie TTL, signing algorithm (HMAC-SHA256 via `GUEST_SESSION_SECRET`), or revocation sync with `order_access_tokens.revoked_at`.

---

## 7. Business Workflow Audit

1. **WhatsApp-First Boundary & Privacy**: Well-enforced across all documents (`Persist First, Link Second`, zero measurements/addresses/payment proofs/tokens in `wa.me` URLs, `whatsapp_link_opened` non-authoritative logging).
2. **Strict 24h Thrift Hold Auto-Expiry**:
   - `TIANAH_EMPIRE_ARCHITECTURE.md` §5/§6.4 resolves an earlier flaw in `docs/workflows-and-migrations.md` / `docs/database-schema.md`: unpaid holds expire at `expires_at <= now()` across **all** pre-payment stages (`pending_whatsapp` through `payment_pending`), not only `pending_whatsapp`, and WhatsApp chats never pause/extend holds.
3. **Custom Fashion 100% Production Gate & Post-Production Amendments**:
   - Custom fashion supports case-by-case deposits, instalments, and full upfront terms while blocking `in_production` until 100% (`outstanding_balance_minor = 0`, `payment_verification_status = 'fully_verified'`).
   - `TIANAH_EMPIRE_ARCHITECTURE.md` §5 (#7) explicitly catches and resolves the constraint crash if a post-production amendment increases `agreed_total_minor` (transitioning back to `payment_pending` until the added balance is verified); `docs/workflows-and-migrations.md` lacks this explicit transition detail.
4. **General Returns vs. Separate Misdescribed-Item Policy**:
   - Both documents cleanly separate `change_of_mind` / `general_exchange` from `significantly_different_from_description` (`misdescribed_item`), enforce 24h post-delivery/collection reporting (`delivered_at` / `collected_at`), require >=1 photo, lock evidence access, require manual owner review against `original_product_id` + `original_listing_snapshot`, forbid auto-approvals/in-app refunds, and flag legal compliance review without inventing exceptions.
5. **Minor Edge Case in Multi-Item Thrift Orders**:
   - For `claim_category IN ('change_of_mind', 'general_exchange')`, `order_item_id` is currently nullable (`NULL` allowed), whereas `significantly_different_from_description` requires `order_item_id NOT NULL`. In a multi-item thrift order, requiring `order_item_id` on *any* item-level exchange request simplifies replacement tracking and condition notes.

---

## 8. Contradictions and Missing Requirements Register

| ID | Category | Existing Documentation State | Confirmed Requirement / Target | Why It Matters | Required Correction | Blocks Phase 1 Approval? |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **C-1** | Cross-Doc Schema Drift | `docs/database-schema.md` uses `agreement_access_tokens`, `measurements`, nullable `returns_policy_acknowledged_at`, no `requested_fulfilment_preference`, no `'collected'` delivery status, and lacks composite FKs. | `TIANAH_EMPIRE_ARCHITECTURE.md` uses `order_access_tokens`, `measurements_in`, `NOT NULL` acknowledgment, `requested_fulfilment_preference`, `'collected'`, and composite FKs. | Engineers implementing Phase 2 migrations could generate conflicting SQL columns or broken FKs if `docs/` contradicts the master doc. | Sync `docs/*.md` to match `TIANAH_EMPIRE_ARCHITECTURE.md` (or designate `docs/` superseded until synced). | **Yes** (must align before Phase 2 SQL) |
| **C-2** | DB Concurrency Index | `docs/database-schema.md` `uq_one_active_hold_per_product` indexes all `products` where `status = 'held'`. | Only one-of-one thrift items (`is_one_of_one = true`) prohibit concurrent active holds; multi-stock RTW uses `stock_quantity`. | Blocks valid concurrent orders on non-unique `ready_to_wear` stock. | Update `docs/database-schema.md` to scope index `WHERE status = 'held' AND is_one_of_one = true`. | **Yes** |
| **C-3** | Storage RLS Path Index | `docs/security-and-rls.md` checks folder `[1] = auth.uid()` while `TIANAH_EMPIRE_ARCHITECTURE.md` puts `<customer_id>` at folder `[2]` (`custom-requests/<customer_id>/...`). | Private Storage access must accurately restrict by owner or `is_admin()`. | Wrong folder index silently breaks owner access or fails uploads at runtime. | Standardize exact Storage object keys & RLS folder indexes (or enforce server-only signed access with no direct client `SELECT`/`INSERT` on private buckets). | **Yes** |
| **C-4** | Missing Env Var Spec | `TIANAH_EMPIRE_ARCHITECTURE.md` references `CRON_SECRET` and signed `HttpOnly` guest cookies without a dedicated env table; `docs/security-and-rls.md` omits `CRON_SECRET` and `GUEST_SESSION_SECRET`. | All server secrets must be cleanly classified before `.env.example` creation. | Prevents ad-hoc or exposed env vars during Phase 2 scaffolding. | Add complete `.env.example` inventory (`NEXT_PUBLIC_*`, `SUPABASE_SERVICE_ROLE_KEY`, `CRON_SECRET`, `GUEST_SESSION_SECRET`) to `TIANAH_EMPIRE_ARCHITECTURE.md`. | **Yes** (quick fix) |
| **C-5** | Docs Missing Admin Bootstrap & Vercel Cron | `docs/security-and-rls.md` & `docs/workflows-and-migrations.md` omit `seyontovisode2@gmail.com` bootstrap lock and Vercel Cron expiry runner. | First admin bootstrap must be protected/server-side/audited; hosting is Vercel; 24h holds auto-release. | Ensures migration & Vercel setup don't omit cron or bootstrap protections. | Add bootstrap & Vercel Cron specs to `docs/security-and-rls.md` and `docs/workflows-and-migrations.md`. | **Yes** |
| **C-6** | Returned Item Re-Listing Lifecycle | Docs state `sold` thrift items cannot be purchased again, without specifying admin re-listing after physical return/exchange completion. | Owner reviews returned item condition & approves discretionary/misdescribed exchanges manually. | Clarifies catalog state integrity when a physical garment is returned. | Document manual admin inspection/re-drafting workflow (never automatic re-activation) for returned items. | **No** (Phase 2/5 refinement) |

---

## 9. Decision Register

### A. Confirmed Decisions *(Already Approved by Owner — Do Not Re-Ask)*
- Brand (`TIANAH EMPIRE`), Repo (`Samstic/tianah-empire-storefront`), Women's fashion focus, Next.js App Router + TypeScript + Tailwind CSS, Vercel hosting, Google AI Studio dev, GitHub SCM.
- Independently owned Supabase backend (PostgreSQL, Auth, Storage, RLS); zero secondary backends.
- NGN currency only; inches (`in`) only for body measurements; digital & physical pattern drafting deliverables supported.
- Thrift checkout supports guests and registered customers; custom fashion requests require registered accounts.
- Strict 24-hour automatic thrift reservation expiry (WhatsApp chats never pause/extend holds); no concurrent one-of-one reservations; no in-app payment gateway at launch.
- WhatsApp-first coordination with website as authoritative record; safe `wa.me` links only (no measurements, addresses, payment proofs, or tokens); opening WhatsApp never proves sent/agreed.
- Pickup or delivery; delivery fees quoted on WhatsApp (not auto-calculated) and included in customer-confirmed versioned agreement totals.
- Custom fashion payment terms negotiated case by case (deposit/instalments/full upfront), with **100% manual admin verification required before production begins**; payment claims never auto-mark paid.
- Strict no-refund default (voluntary owner exceptions only); discretionary 24h post-delivery/collection exchanges with clear photos; separate 24h misdescribed-item complaint category with clear photos, original listing review, and owner-determined exchange/refund (zero automation); legal compliance flagged without inventing exceptions.
- Initial admin email `seyontovisode2@gmail.com` via protected, audited server-side bootstrap; public signup never grants admin; service-role keys never reach client code; RLS on all tables & buckets.

### B. Technical Recommendations *(Engineering Best Practices)*
1. **Scoped `order_access_tokens` + `HttpOnly` Signed Cookie Exchange**: Exchange URL tokens on `/orders/access` into an `HttpOnly`, `SameSite=Lax`, `Secure` cookie (`GUEST_SESSION_SECRET`) with a 24-hour or post-completion TTL, preventing secret leakage via browser history or `Referer` headers.
2. **Server-Signed Access Only for Private Storage Buckets**: Deny direct `anon`/`authenticated` `SELECT`/`INSERT` on `custom-references`, `payment-proofs`, `return-evidence`, and `pattern-deliverables` in favor of server-verified short-TTL signed URLs (`POST /api/uploads/sign`), avoiding guest-vs-auth RLS folder mismatches while preserving strict ownership checks.
3. **Hybrid Vercel Cron + Inline DB Expiry Checks**: Run `vercel.json` Cron every 5–10 minutes (`CRON_SECRET`) and check `expires_at <= now()` inside availability RPCs so expired holds release instantaneously on customer traffic.
4. **Composite FKs + Full Purchase-Time `order_items` Snapshots**: Enforce relational integrity across multi-item orders and preserve advertised product descriptions/measurements/photos immutably for misdescribed-item reviews.
5. **Always Require `order_item_id` on Item Exchanges/Complaints**: Even in multi-item thrift orders, binding a return/exchange/complaint to a specific `order_item_id` keeps replacement tracking unambiguous.

### C. Owner Decisions Required *(Genuine Business/Product Decisions Only)*
Detailed in **Section 12 (Outstanding Owner Decisions)** below covering:
1. Guest order access & lost-link recovery mechanism.
2. Thrift order payment timing (courier dispatch vs. studio pickup cash/POS).
3. Bank account details visibility & transfer receipt submission channel.
4. Automated transactional email notifications at launch.
5. Formal legal compliance sign-off on returns/refunds/misdescription policy copy.

### D. Deferred Decisions *(Safe to Defer Past Phase 1)*
- **Automated Online Payment Gateway Integration** (Paystack/Flutterwave/etc. — confirmed *not* at launch; schema `payments` table can add gateway providers later).
- **Post-Signup Guest Order Claiming** (linking earlier guest `orders` by verified email/WhatsApp into a newly registered customer `account`).
- **Multi-Warehouse / Multi-Currency / International Shipping Zones** (NGN-only single-studio launch confirmed).
- **WhatsApp Cloud API Webhook Automation** (launch uses deterministic `wa.me` deep links + manual admin recording).
- **Returned Thrift Garment Automated Restocking Rules** (manual admin catalog handling suffices at launch).

---

## 10. Technical Recommendations & Trade-Offs

| Recommendation | Chosen Approach | Alternative Considered | Trade-Off Analysis |
| :--- | :--- | :--- | :--- |
| **Private Storage Access** | Server-verified `POST /api/uploads/sign` generating 5–15m signed URLs (denying direct client Storage queries on private buckets) | Direct Supabase client Storage RLS per user folder | Slightly more server route code, **but** supports both guest (`auth.uid() IS NULL`) and registered orders uniformly with strict MIME/size/order checks and zero path-index RLS bugs. |
| **Guest Session Handling** | Short-hash `order_access_tokens` exchanged into an HMAC-signed `HttpOnly` cookie | Keeping `?token=` in query strings across pages | Eliminates `Referer` and screenshot token leaks while requiring `GUEST_SESSION_SECRET` and explicit revocation checks against DB. |
| **24h Hold Expiry** | Vercel Cron (`vercel.json`) + inline DB check inside RPCs | Supabase `pg_cron` only or Vercel Cron only | Hybrid approach works cleanly on Supabase Free/Pro tiers and Vercel Hobby/Pro without leaving stale `reserved` garments between cron intervals. |
| **Returned Item `order_item_id`** | Require `order_item_id` on all item-level exchanges & complaints | Optional `order_item_id` for general exchanges | Keeps item-level replacement/condition audit trails exact on multi-item orders with minimal UI friction. |

---

## 11. Phase 1 Readiness Assessment

| Assessment Area | Status | Evidence from Project Documentation | Required Action Before Phase 2 |
| :--- | :--- | :--- | :--- |
| **1. Application Architecture** | **Complete** *(minor env table needed)* | `TIANAH_EMPIRE_ARCHITECTURE.md` §§1–4 cleanly defines Next.js App Router, TypeScript, Tailwind, Zod, RSC/client boundaries, and folder structure. | Add centralized `.env.example` variable table (including `CRON_SECRET`, `GUEST_SESSION_SECRET`). |
| **2. Database Design** | **Needs Revision** *(cross-doc sync)* | `TIANAH_EMPIRE_ARCHITECTURE.md` §6 resolves composite FKs, `order_access_tokens`, `is_one_of_one` hold index, and `'collected'` status, **but** `docs/database-schema.md` still contains older conflicting definitions. | Reconcile `docs/database-schema.md` with `TIANAH_EMPIRE_ARCHITECTURE.md` §6 (or deprecate conflicting sections). |
| **3. Security & Access Control** | **Needs Revision** *(cross-doc sync)* | `TIANAH_EMPIRE_ARCHITECTURE.md` §7 + §6.4 cover `prevent_role_escalation`, `bootstrap_initial_admin()`, `grant_admin_role()`, and RLS matrix; `docs/security-and-rls.md` omits bootstrap & has `[1]` vs `[2]` Storage path mismatch. | Align `docs/security-and-rls.md` with §6.4/§7 and standardize server-signed private Storage access. |
| **4. Business Workflows** | **Complete** *(pending owner Qs)* | `TIANAH_EMPIRE_ARCHITECTURE.md` §8 & `docs/workflows-and-migrations.md` cover thrift, custom fashion (inches, digital/physical patterns, 100% gate), and separated general vs. misdescribed returns. | Resolve owner decisions #1–#3 in Section 12 and confirm multi-item return `order_item_id` handling. |
| **5. WhatsApp Integration Boundaries** | **Complete** | `TIANAH_EMPIRE_ARCHITECTURE.md` §8.1 & `docs/architecture.md` §5.1 strictly prohibit PII/measurements/addresses/proofs/tokens in `wa.me` URLs and enforce non-authoritative logging. | None for Phase 1; enforce with unit tests in Phase 3. |
| **6. Payments & Financial Records** | **Complete** *(pending owner Q2–Q3)* | NGN integer kobo, append-only `agreement_versions` + `payment_schedule_items`, WhatsApp-quoted delivery fee in totals, manual admin verification, and custom 100% gate documented in §6/§8.3. | Owner sign-off on thrift dispatch vs. pickup payment timing & receipt workflow. |
| **7. Inventory & Reservations** | **Needs Revision** *(cross-doc sync)* | `TIANAH_EMPIRE_ARCHITECTURE.md` §5/§6 fixes `is_one_of_one` partial index and all-stage 24h expiry; `docs/database-schema.md` & `docs/workflows-and-migrations.md` lag behind. | Update `docs/database-schema.md` & `docs/workflows-and-migrations.md` to match §6.3–6.4. |
| **8. Storage & Evidence Management** | **Needs Revision** *(path alignment)* | 5 buckets defined (`product-media`, `custom-references`, `payment-proofs`, `return-evidence`, `pattern-deliverables`) with 24h defect/misdescription photo mandates, but folder index `[1]` vs `[2]` differs across docs. | Standardize path/signed-URL policy across `docs/security-and-rls.md` and master spec. |
| **9. Deployment Architecture** | **Complete** *(env list pending)* | Vercel hosting + `vercel.json` Cron + independently owned Supabase clearly specified in `TIANAH_EMPIRE_ARCHITECTURE.md` §2. | Document full `.env.example` variable set and verify Vercel/Supabase env setup in Phase 2. |
| **10. Development & Governance** | **Complete** | `TIANAH_EMPIRE_ARCHITECTURE.md` §§9–10 & `docs/ai-coding-rules.md` define strict TS, no fabricated data/mock flows, Supabase CLI migrations, forward rollbacks, and GitHub PR verification. | Keep `docs/ai-coding-rules.md` synced on `order_access_tokens` terminology if needed. |

---

## 12. Outstanding Owner Decisions Required

### Decision 1: Guest Order Tracking & Link Recovery UX
- **Exact Question**: Since security tokens must never be placed in WhatsApp URLs, how should guest shoppers access and recover their private `/orders/[orderNumber]` and `/agreements/review/[token]` portal links if they close their browser after submitting an order?
- **Why Necessary**: Guests must confirm recorded agreements, upload payment claims/proofs, and submit 24-hour exchange or misdescribed-item complaints with photos without creating an account.
- **Available Options**:
  - **Option A (Recommended)**: Display/copy-protect the secure link once on the immediate confirmation screen **and** send it to the guest's email if provided, plus offer a recovery lookup page requiring `order_number` + matching `customer_whatsapp` verified via one-time code (email/manual WhatsApp assistance).
  - **Option B**: Confirmation screen link + optional email only; if lost, guest contacts the owner on WhatsApp to trigger a fresh one-time link sent via email or read-only verification.
  - **Option C**: Require optional email on guest checkout so every guest always receives a persistent portal recovery email.
- **Depends On Answer**: Exact schema constraints on `orders.customer_email`, `/orders/access` UX, and guest recovery API endpoints in Phase 4.

### Decision 2: Thrift Order Payment Timing (Delivery Dispatch vs. Studio Pickup)
- **Exact Question**: For thrift orders, is 100% verified upfront NGN bank transfer required before courier dispatch, and is payment upon studio pickup (cash/POS verified at collection) permitted?
- **Why Necessary**: Custom fashion is confirmed at 100% verified payment before production, whereas thrift orders must not inherit unconfirmed rules. The fulfilment gate (`in_fulfilment` / `ready_for_pickup`) depends on whether pickup orders may be marked ready before payment is verified.
- **Available Options**:
  - **Option A (Recommended)**: Require 100% verified upfront NGN payment before courier dispatch **and** before holding beyond 24h—while optionally allowing agreed pay-on-pickup **only** if paid/verified within the 24-hour hold or converted upon verified pickup deposit.
  - **Option B**: Require 100% verified upfront NGN payment within 24 hours for **all** thrift orders (both delivery and pickup) before `in_fulfilment`.
  - **Option C**: Allow unpaid pickup reservations to be held longer than 24h *(conflicts with confirmed 24h auto-release policy — not recommended)*.
- **Depends On Answer**: Thrift `orders` state transition guards (`agreement_confirmed` → `ready_for_pickup` vs. `payment_verified`) and `verify_payment()` logic in Phase 2/3.

### Decision 3: Bank Account Details Display & Payment Receipt Channel
- **Exact Question**: Should TIANAH EMPIRE bank transfer details be displayed inside the confirmed website agreement view (only after customer agreement confirmation), shared exclusively inside the WhatsApp chat, or both—and should customers submit payment receipts on the website (`payment-proofs`), via WhatsApp, or both?
- **Why Necessary**: Determines whether Phase 4 needs a customer-facing bank details card and upload form on `/orders/[orderNumber]` and `/account`, or an admin-only proof attachment flow.
- **Available Options**:
  - **Option A (Recommended)**: Display bank transfer instructions on the website **only after** `agreement_confirmed` (so no customer transfers money before terms & total are confirmed), and allow receipt upload on the website *or* WhatsApp logging by admin.
  - **Option B**: Share bank details only in WhatsApp after confirmation; admin logs claims/receipts in `/admin/payments`.
- **Depends On Answer**: UI scope on `/orders/[orderNumber]` & `/account`, `payments` claim route requirements, and bank-detail config env vars.

### Decision 4: Automated Transactional Emails at Launch
- **Exact Question**: Should automated transactional emails (e.g., 24-hour reservation expiry alert, agreement-ready confirmation link, payment verified notice) be configured via an email provider/Supabase SMTP at launch, or deferred in favor of website status banners + direct WhatsApp updates?
- **Why Necessary**: Impacts third-party provider secrets (e.g., Resend/SMTP), `.env.example`, and Phase 2/4 integration scope.
- **Available Options**:
  - **Option A**: Configure lightweight transactional email (e.g., Resend/SMTP) for registered users and guests who supply an email.
  - **Option B (Recommended for fastest v1 launch)**: Rely on website portal status banners + `communication_logs` admin alerts for WhatsApp follow-up initially, deferring automated email provider setup until post-launch if needed.
- **Depends On Answer**: Whether an email provider is provisioned in Phase 2 and whether `expiry_notified_at` triggers an outbound email job.

### Decision 5: Legal Compliance Review of Thrift Return, Exchange & Misdescription Copy
- **Exact Question**: Have the proposed Thrift No-Refund Default, 24-Hour Discretionary Exchange, and 24-Hour Misdescribed-Item Policies been reviewed against applicable consumer-protection and e-commerce regulations for TIANAH EMPIRE's operating jurisdiction?
- **Why Necessary**: Engineering cannot invent statutory exceptions or legal disclaimers; storefront pre-order disclosures (`/policies/returns` and checkout banner) must publish owner-approved, legally vetted policy copy.
- **Available Options**: Owner conducts legal/compliance review before Phase 6 launch and supplies final approved wording (or flags mandatory statutory clauses to add).
- **Depends On Answer**: Final copy on `/policies/returns`, `/shop/[slug]`, Cart Drawer, and `/request-order` prior to production launch (Phase 6).

---

## 13. Final Recommendation

### Verdict: **Ready After Corrections**

The reconciled architecture in `TIANAH_EMPIRE_ARCHITECTURE.md` covers all confirmed technical, security, database, WhatsApp-first, and business requirements at a production-grade architectural standard. **However, Phase 1 should NOT be marked unconditionally approved until:**
1. The **5 cross-document contradictions / gaps** in Section 8 (`C-1` through `C-5`) are cleaned up so `docs/*.md` and `TIANAH_EMPIRE_ARCHITECTURE.md` agree on exact table names, column names, composite FKs, Storage path conventions, admin bootstrap rules, Vercel Cron, and `.env.example` secrets.
2. The **owner answers Decisions 1–4** in Section 12 (and schedules Decision 5 legal review prior to production launch).

Phase 1 approval remains **exclusively with the project owner** following review of this audit.

---

## 14. Exact Phased Boundary & Next Steps Before Phase 2

- **Phase 0**: **Completed** *(direction, requirements capture, workspace HTTP placeholder preparation)*.
- **Phase 1**: **Current — Architecture & Technical Foundation Review** *(must be formally approved by the owner after closing corrections and Section 12 decisions)*.
- **Phase 2**: **Must NOT begin until Phase 1 is formally approved.**

### Exact Checklist Required Before Starting Phase 2
1. **Owner Sign-Off**: Owner reviews `TIANAH_EMPIRE_ARCHITECTURE.md` and `TIANAH_EMPIRE_PHASE_1_REVIEW.md`, and provides decisions for **Decisions 1–4** (plus launch plan for Decision 5).
2. **Documentation Sync (Small Pre-Phase 2 Cleanup)**:
   - Update `TIANAH_EMPIRE_ARCHITECTURE.md` with the complete `.env.example` secret/env table (`CRON_SECRET`, `GUEST_SESSION_SECRET`, `SUPABASE_SERVICE_ROLE_KEY`, `NEXT_PUBLIC_*`), cookie TTL/revocation details, `order_item_id` rule for multi-item returns, and returned-item restocking note.
   - Sync `docs/architecture.md`, `docs/database-schema.md`, `docs/security-and-rls.md`, `docs/workflows-and-migrations.md`, and `docs/ai-coding-rules.md` to eliminate all `C-1`–`C-5` contradictions.
3. **Formal Phase 1 Approval**: Owner explicitly confirms Phase 1 approval, authorizing **Phase 2** (installing Next.js/TypeScript/Tailwind/Supabase packages, creating `.env.example`, authoring Supabase CLI SQL migrations + RLS + Storage + RPCs, generating `src/types/database.ts`, and retiring `server.mjs`).
