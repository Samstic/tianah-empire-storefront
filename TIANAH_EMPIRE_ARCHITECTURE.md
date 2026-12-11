# TIANAH EMPIRE — Master Technical Architecture Specification (Phase 1 Reconciled)

> **Document Status**: Phase 1 Architecture & Technical Foundation Specification (Awaiting Formal Review & Approval)  
> **Repository**: `Samstic/tianah-empire-storefront`  
> **Hosting & Dev Environment**: Vercel (Production Hosting) · Google AI Studio (Development) · GitHub (Source Control)  
> **Backend Ownership**: Independently owned and controlled **Supabase** project (PostgreSQL, Auth, Storage, RLS)  
> **Initial Administrator Email**: `seyontovisode2@gmail.com` (protected, audited, server-side first-admin bootstrap)

---

## Classification Legend (Implemented vs. Confirmed vs. Proposed vs. Unresolved)

To prevent confusion between completed workspace preparation, owner-confirmed business policy, and unimplemented technical designs:

- **Implemented Functionality (Current Disk State)**: Only what is physically verified in the workspace today (`README.md`, minimal zero-dependency `package.json`, `server.mjs` HTTP placeholder on port `3000`, `docs/*.md`, and this specification). Zero Next.js, Tailwind CSS, TypeScript, or Supabase migrations/code have been written or installed.
- **Confirmed Decisions**: Business, service, hosting, currency, policy, and security rules explicitly approved by TIANAH EMPIRE.
- **Proposed Technical Designs Awaiting Review**: The Next.js architecture, PostgreSQL tables, composite constraints, triggers, RPCs, RLS policies, Storage paths, and Vercel Cron design proposed herein for Phase 1 approval.
- **Unresolved Decisions**: Specific operational/legal choices intentionally left open in Section 11 for the owner's decision (never silently invented by engineering).

---

## 1. Executive Architecture Overview

**TIANAH EMPIRE** is a women's fashion commerce and bespoke tailoring platform built around a **human-assisted, WhatsApp-first business model** serving three product/service lines in **NGN** (`₦`, stored as integer minor units / kobo):

1. **Curated Thrift Clothing** (primarily one-of-one garments with condition grading, flat garment measurements, and strict 24-hour reservation holds; guest or registered checkout).
2. **Custom Dressmaking** (bespoke garment commissions for registered customers; body measurements strictly in **inches (`in`)**, private inspiration images, case-by-case WhatsApp payment terms, 100% verified payment gate before production).
3. **Pattern Drafting Services** (bespoke pattern drafting for registered customers; inches-only measurements; supports **digital**, **physical**, or **digital + physical** deliverables).

### 1.1 Implemented vs. Planned Functionality Audit

| Layer | Current Implemented State (Verified on Disk) | Planned Target Architecture (Post-Phase 1 Approval) |
| :--- | :--- | :--- |
| **Workspace Files** | `README.md`, minimal `package.json`, `server.mjs` placeholder (`0.0.0.0:3000`), empty `node_modules/`, `docs/*.md`, `TIANAH_EMPIRE_ARCHITECTURE.md`. | Modular Next.js App Router + TypeScript + Tailwind CSS app under `src/` and `supabase/` (`server.mjs` retired). |
| **Dependencies** | Zero runtime or dev dependencies installed. | Next.js, React, TypeScript, Tailwind CSS, Zod, `@supabase/ssr`, `@supabase/supabase-js`, `server-only`. |
| **Git State in Container** | `.git` directory is absent inside the runtime container. | Scoped branch PR workflow synced and diff-verified on GitHub (`Samstic/tianah-empire-storefront`) before merging to `main`. |
| **Supabase Backend** | Zero migrations, tables, RLS policies, Storage buckets, or client modules exist yet. | Independently owned Supabase PostgreSQL schema with RLS on every table/bucket, triggers, atomic RPCs, and 5 Storage buckets. |
| **Storefront & Admin** | Placeholder HTTP response on port `3000` only. | Public storefront `(storefront)`, customer portal, server-gated `(admin)` console, WhatsApp handoff, and Vercel Cron expiry sweep. |

### 1.2 Confirmed Business & Platform Decisions

- **Storefront vs. WhatsApp Boundary**: The website is the storefront, customer portal, and authoritative business record system. **WhatsApp Business** is the primary human communication and negotiation channel (thrift orders, price negotiations, delivery arrangements/fees/dates, custom fashion requests, quotes, amendments, and general enquiries). WhatsApp activity never creates binding agreements or verified payments—only owner-recorded, customer-confirmed website agreements and admin-verified payments are authoritative.
- **Thrift Order Payment Timing (Mandatory Delivery & Pickup Rules)**: Every thrift order requires **100% of the agreed total** (including agreed delivery fee) to be received and manually verified by an authorized administrator **within the 24-hour reservation window**. Courier dispatch and studio pickup handover are strictly prohibited until payment is verified. **Pay-on-pickup, pay-on-delivery, and partial-payment exceptions are NOT permitted** for thrift orders. Claims, negotiations, and pending quotes never pause, extend, or reset the 24-hour timer; unverified orders expire automatically at 24 hours and release inventory.
- **Custom Fashion Payment Policy (Kept Separate)**: Custom dressmaking and pattern drafting support case-by-case WhatsApp payment arrangements (deposits, instalments, or full upfront), with **100% of the agreed amount received and manually verified before production begins**.
- **Bank Transfer Details & Payment Receipts**: Bank transfer details are displayed on the website **only after** the customer confirms the recorded agreement. Customers upload receipts securely through their order portal (`payment-proofs`), and admins may also record payment evidence received on WhatsApp. Claims/receipts never auto-mark orders paid.
- **Guest Access & Lost-Link Recovery**: Thrift checkout supports guests and registered customers; custom requests require registered accounts. Guests receive an immediate post-checkout portal link (+ email copy if supplied) and can recover lost links via `/orders/recover` using `order_number` + one-time verification of their registered WhatsApp number. Permanent tokens are never sent in WhatsApp URLs.
- **Customer Notification Preferences**: Customers must actively select `whatsapp_only`, `email_only`, or `both` (**no default selection**) and may update it later; preferences never affect order validity, 24h expiry, or payment rules, and the website portal remains authoritative regardless of delivery outcome.
- **Measurements & Pattern Deliverables**: Pattern drafting supports digital and physical deliverables; all body measurements enforce **inches (`in`)** only.
- **Returns, Refunds, Exchanges & Misdescribed Items**: Strict **no-refund** default (owner voluntary exceptions only); discretionary exchanges within 24h of delivery/collection with mandatory defect photos; **separate 24h complaint category** for items significantly different from advertised descriptions with mandatory photos, original listing comparison, and owner-determined exchange or refund (zero auto-approvals). Returned one-of-one items are never auto-reactivated.

---

## 2. Technology and Infrastructure Decisions

| Concern | Confirmed / Proposed Choice | Architectural Role & Ownership Constraint |
| :--- | :--- | :--- |
| **Web Framework** | **Next.js (App Router)** *(Confirmed)* | Unified Server Components, Route Handlers (`/api/*`), and client leaf views deployed on Vercel. |
| **Language** | **TypeScript (`strict: true`)** *(Confirmed)* | Strict compile-time safety (`noUncheckedIndexedAccess: true`), zero `any` or unvalidated casts. |
| **Styling** | **Tailwind CSS (`@import "tailwindcss";`)** *(Confirmed)* | Design tokens and utility classes in `src/app/globals.css`; no separate CSS frameworks. |
| **Validation** | **Zod** *(Proposed)* | Shared schemas for storefront/admin forms and mandatory server-side payload validation. |
| **Database, Auth & Storage** | **Independently Owned Supabase** *(Confirmed)* | Sole backend system of record (PostgreSQL, Auth, Storage, RLS). Zero secondary backends, Firebase, or Cloud SQL substitutions. |
| **Production Hosting** | **Vercel** *(Confirmed)* | Hosts Next.js SSR/API routes and scheduled Vercel Cron triggers (`CRON_SECRET`-authenticated). |
| **Development & SCM** | **Google AI Studio + GitHub (`Samstic/tianah-empire-storefront`)** *(Confirmed)* | All GitHub changes must be verified (lint, typecheck, build, diff review) before merging to `main`. |
| **Communication Handoff** | **WhatsApp Business (`wa.me` deep links)** *(Confirmed)* | Triggered strictly *after* Supabase persistence; carries safe identifying info only. |

### 2.1 Vercel Serverless & Automatic 24-Hour Expiry Topology
Because Vercel hosts Next.js in stateless serverless functions (no persistent in-memory cron daemon):
1. **Scheduled Sweep**: A `vercel.json` Cron Job invokes `POST /api/internal/cron/release-reservations` (authenticated with `Authorization: Bearer <CRON_SECRET>`) every 5–15 minutes to execute `public.release_expired_reservations()`.
2. **Just-in-Time Database Guard**: Every availability-sensitive RPC (`create_order_with_reservation`, `record_agreement_version`, `confirm_agreement_version`, `verify_payment`, `update_product_stock`) and storefront/cart availability check locks the product row (`SELECT ... FOR UPDATE`) and filters active holds using `expires_at > now()` inside PostgreSQL so an expired 24-hour reservation **never** consumes remaining stock, blocks a new shopper, or gets resurrected between cron runs.

---

## 3. Application Architecture & Module Boundaries

### 3.1 Rendering & Data-Access Boundaries
- **React Server Components (Default)**: Load catalog items, authenticated customer portals, and `/admin/*` views on the server using `@supabase/ssr` cookie sessions (`supabase.auth.getUser()`).
- **Client Components (`"use client"`, Leaf Only)**: Restricted to interactive cart state (`localStorage` storing `{ productId, quantity }` only—never prices, measurements, addresses, or tokens), filter controls, media uploaders, and admin editors.
- **Server Endpoints (`src/app/api/*`)**: Perform Zod validation, query PostgreSQL for authoritative NGN prices/stock, execute `SECURITY DEFINER` RPCs or `service_role` calls, issue short-TTL Storage signed URLs, and log events to `communication_logs` / `admin_audit_logs`.
- **Hard Isolation Rules**:
  1. `src/lib/domain/*` must remain pure TypeScript (zero React, Next.js UI, or browser globals).
  2. `(storefront)` routes and `components/storefront/*` must **never** import `components/admin/*` or `src/lib/supabase/admin.ts`.
  3. `src/lib/supabase/admin.ts` must begin with `import "server-only";` so any accidental client import fails compilation.

### 3.2 Storefront & Customer Portal Responsibilities (`(storefront)`)
- **Catalog & Pre-Order Policy Disclosure**: `/shop` and `/shop/[slug]` show active/reserved status, condition grade, flat garment dimensions, and the **Thrift No-Refund, 24-Hour Discretionary-Exchange & Misdescribed-Item Policies** clearly prior to order submission (re-confirmed via `returns_policy_acknowledged_at` on `/request-order`).
- **Guest & Registered Thrift Request (`/request-order`)**: Guests submit name, WhatsApp number, optional email (required if selecting `email_only` or `both`), explicit notification preference (**no default**), and fulfilment preference (`delivery` | `pickup`); registered customers attach `customer_id`. Locks one-of-one inventory for 24 hours (`TE-ORD-*`), sets an HMAC-signed `HttpOnly` guest portal cookie, displays the one-time secure access link immediately (+ sends via email if email supplied & provider configured), and returns a safe WhatsApp link.
- **Lost-Link Recovery (`/orders/recover`)**: Allows guests who closed their receipt tab to enter `order_number` and verify ownership of the registered WhatsApp number via a single-use one-time code before rotating/issuing a fresh `order_access_tokens` link without exposing private order data beforehand.
- **Order Tracking, Post-Confirmation Bank Details, Payment Claims & 24h Returns (`/orders/[orderNumber]`)**: Accessible to authenticated owners (`customer_id = auth.uid()`) or validated guest sessions. Displays 24-hour countdown/expiry, **displays bank transfer details ONLY after `agreement_confirmed`**, provides private payment-receipt upload (`payment-proofs`), allows updating `notification_preference`, displays delivery/collection timestamps, and hosts the **24-hour Exchange / Misdescribed-Item Complaint intake** (requiring `order_item_id` and mandatory photos).
- **Agreement Confirmation (`/agreements/review/[token]` & `/account`)**: Displays the current immutable `agreement_versions` breakdown (NGN base price, additional charges, amendment fees, quoted delivery fee, total, payment arrangement/schedule, fulfilment method, expected date, and prior version history) for explicit customer **Confirm** or **Decline**.
- **Custom Fashion Intake (`/custom-orders` & `/account`)**: Mandatory Supabase Auth registration/login. Captures service type (`custom_dressmaking` | `pattern_drafting`), pattern deliverable (`digital_pattern` | `physical_pattern` | `digital_and_physical_pattern`), measurements strictly in **inches (`in`)**, explicit `notification_preference` (**no default**), style/fabric notes, private inspiration images, post-confirmation bank details, and live payment ledger.

### 3.3 Private Administration Dashboard Responsibilities (`(admin)`)
Server-gated by `supabase.auth.getUser()` + `profiles.role === 'admin'` and protected by PostgreSQL RLS:
1. **Negotiation Queue (`/admin/negotiations`)**: Active thrift holds (`pending_whatsapp`, `negotiating`) with live non-extendable 24h countdowns + expired hold warnings, and custom requests (`submitted`, `negotiating`).
2. **Agreements & Revisions (`/admin/agreements`)**: Create/revise append-only `agreement_versions` (`v1`, `v2`, `v3...`) and `payment_schedule_items`, recording WhatsApp-negotiated NGN pricing, delivery fees, fulfilment method, dates, and payment terms.
3. **Manual Payment Verification (`/admin/payments`)**: Inspect customer receipts via signed URLs; attach payment evidence received via WhatsApp into `payment-proofs`; verify 100% settled NGN amounts (within 24h for thrift; tracked milestones + 100% gate for custom fashion).
4. **Orders & Inventory (`/admin/orders`, `/admin/products`)**: Manage catalog, condition grades, one-of-one stock, order progression (blocking dispatch and pickup handover until payment verified), and **manual post-return inspection** (re-list as `draft`, keep unavailable, or `archived`).
5. **Custom Requests & Deliverables (`/admin/custom-requests`)**: Review inches measurements, private inspiration images, 100% payment gate status, fitting readiness, and upload digital pattern deliverables to `pattern-deliverables`.
6. **Deliveries (`/admin/deliveries`)**: Record courier dispatch, studio pickup readiness, digital pattern delivery, and exact `delivered_at` / `collected_at` timestamps (which start the 24-hour return/complaint clock)—strictly gated on verified payment.
7. **Returns, Exchanges & Misdescribed-Item Complaints (`/admin/returns`)**: Separates ordinary change-of-mind/general exchange requests from `significantly_different_from_description` complaints; displays the **original product listing reference & purchase-time snapshot** side-by-side with uploaded photos (via short-TTL signed URLs) and 24-hour timing flags; records owner decisions, reasons, approved NGN amounts (if any), and off-website completion.
8. **Admin Governance, Notification & Audit Logs (`/admin/settings`)**: View `admin_audit_logs`, `notification_logs` delivery attempts/failures, and grant/revoke staff admin roles (existing verified admins only).

---

## 4. Proposed Project Structure

```text
tianah-empire-storefront/
├── TIANAH_EMPIRE_ARCHITECTURE.md          # Phase 1 reconciled master architecture spec
├── docs/                                  # Detailed supporting domain specs (synchronized with this specification for Phase 1 review)
├── supabase/
│   ├── config.toml
│   ├── migrations/                        # Append-only timestamped SQL migrations (RLS coupled)
│   └── seed.sql                           # Structural categories only (no fake products or plaintext secrets)
├── public/
│   └── brand/                             # Static brand logos/wordmarks only (never fake product photos)
├── src/
│   ├── app/
│   │   ├── (storefront)/
│   │   │   ├── layout.tsx
│   │   │   ├── page.tsx                   # Brand storefront & curated active pieces
│   │   │   ├── shop/
│   │   │   │   ├── page.tsx               # Thrift & ready-to-wear catalog
│   │   │   │   └── [slug]/page.tsx        # Condition grade, garment measurements (in), policy disclosure
│   │   │   ├── request-order/page.tsx     # Guest or registered thrift request + 24h hold creation
│   │   │   ├── orders/
│   │   │   │   ├── recover/page.tsx       # Guest lost-link recovery (order_number + WhatsApp OTP)
│   │   │   │   └── [orderNumber]/page.tsx # Order tracking, post-confirm bank details, payment claim & 24h returns
│   │   │   ├── agreements/review/[token]/page.tsx # Secure token -> HttpOnly session review & confirmation
│   │   │   ├── custom-orders/page.tsx     # Auth-required dressmaking & pattern drafting intake (inches)
│   │   │   ├── policies/returns/page.tsx  # General no-refund/24h exchange + separate misdescribed-item policy
│   │   │   └── account/page.tsx           # Registered customer orders, custom requests, measurements, notification pref
│   │   ├── (admin)/admin/
│   │   │   ├── layout.tsx                 # Server-verified admin gate (getUser + profiles.role === 'admin')
│   │   │   ├── page.tsx                   # Queue overview & expiring 24h hold alerts
│   │   │   ├── negotiations/page.tsx
│   │   │   ├── agreements/page.tsx
│   │   │   ├── payments/page.tsx
│   │   │   ├── orders/page.tsx
│   │   │   ├── returns/page.tsx           # Returns, exchanges & misdescribed-item side-by-side review
│   │   │   ├── custom-requests/page.tsx
│   │   │   ├── deliveries/page.tsx
│   │   │   ├── products/page.tsx
│   │   │   └── settings/page.tsx
│   │   ├── auth/
│   │   │   ├── login/page.tsx
│   │   │   ├── register/page.tsx
│   │   │   └── callback/route.ts
│   │   ├── api/
│   │   │   ├── health/route.ts
│   │   │   ├── cart/validate/route.ts
│   │   │   ├── orders/route.ts            # Guest/auth thrift order creation + 24h reservation RPC
│   │   │   ├── orders/access/route.ts     # Exchanges raw guest token for HMAC-signed HttpOnly cookie
│   │   │   ├── orders/recover/route.ts    # Guest OTP challenge creation & verification
│   │   │   ├── notifications/preference/route.ts # Update customer/order notification preference
│   │   │   ├── returns/route.ts           # Submit item-level exchange or misdescribed-item complaint (24h check + photos)
│   │   │   ├── custom-requests/route.ts   # Auth-required custom fashion intake
│   │   │   ├── agreements/[id]/confirm/route.ts
│   │   │   ├── payments/claim/route.ts
│   │   │   ├── uploads/sign/route.ts      # Server-validated signed upload & read URLs for private buckets
│   │   │   ├── internal/cron/release-reservations/route.ts # Vercel Cron secret-gated 24h sweep
│   │   │   └── admin/...                  # Admin-gated routes (agreements, verify-payment, return-decision, delivery, roles)
│   │   ├── layout.tsx
│   │   └── globals.css
│   ├── components/
│   │   ├── ui/
│   │   ├── shared/
│   │   ├── storefront/
│   │   └── admin/
│   ├── lib/
│   │   ├── supabase/
│   │   │   ├── client.ts                  # Publishable key browser client
│   │   │   ├── server.ts                  # SSR cookie client
│   │   │   ├── middleware.ts
│   │   │   └── admin.ts                   # `import "server-only"` privileged secret-key client
│   │   ├── domain/                        # Pure TS state machines, NGN math, WhatsApp safe builder
│   │   │   ├── inventory.ts
│   │   │   ├── orders.ts
│   │   │   ├── returns.ts
│   │   │   ├── custom-requests.ts
│   │   │   ├── agreements.ts
│   │   │   ├── payments.ts
│   │   │   ├── deliveries.ts
│   │   │   └── whatsapp.ts
│   │   ├── validators/                    # Zod schemas (NGN integer minor units, inches-only measurements)
│   │   └── utils/
│   │       ├── currency.ts
│   │       ├── tokens.ts                  # CSPRNG token gen, SHA-256 hashing, HttpOnly guest session signing
│   │       └── references.ts
│   ├── hooks/
│   └── types/
│       ├── database.ts                    # Generated via Supabase CLI (`supabase gen types typescript`)
│       └── domain.ts
├── .env.example
├── vercel.json                            # Cron schedule for reservation expiry sweep
├── next.config.ts
├── tsconfig.json
└── package.json
```

---

## 5. Technical Architecture Audit: Contradictions & Weaknesses Resolved

Before finalizing the Phase 1 database and security design below, the existing documentation was audited across 12 architectural dimensions. The following defects and contradictions were discovered and corrected in this specification:

| # | Audit Area | Problem / Contradiction Discovered | Architectural Resolution Applied |
| :--- | :--- | :--- | :--- |
| **1** | **Master Doc vs. Confirmed Decisions** | Prior `TIANAH_EMPIRE_ARCHITECTURE.md` allowed `cm` measurements, nullable `custom_requests.customer_id`, checkout-calculated delivery fees, gateway payment statuses, and listed 8 resolved questions as "unresolved". | Replaced with NGN-only kobo schema, mandatory inches (`in`), auth-required `custom_requests.customer_id NOT NULL`, versioned WhatsApp agreements, and updated Section 11 unresolved list. |
| **2** | **Guest Order Portal & Token Lifecycle** | `agreement_access_tokens` covered `1 : 0..1` agreement review only, leaving guest `/orders/[orderNumber]`, payment claims, and 24-hour post-delivery return/complaint submissions without a unified, non-leaking session model. | Replaced with **`order_access_tokens`** (scoped tokens hashed with SHA-256) paired with an `HttpOnly`, `SameSite=Lax`, `Secure` cookie exchange (`/api/orders/access`) so raw tokens leave URLs immediately and do not leak via `Referer` headers. |
| **3** | **Guest Private Storage RLS Mismatch** | Prior `payment-proofs` Storage RLS required `(storage.foldername(name))[1] = auth.uid()::text`, which fails for guest thrift orders (`auth.uid() IS NULL`). | Standardized `orders/<order_id>/...` paths for `payment-proofs` and `return-evidence`, denied direct `anon` bucket access, and routed both guest and customer uploads/reads through server-verified short-TTL signed URLs (`POST /api/uploads/sign`). |
| **4** | **Multi-Stock vs. One-of-One Hold Concurrency** | A partial unique index `ON inventory_reservations (product_id) WHERE status = 'held'` across *all* products blocked multi-stock holds, while simple `stock_quantity >= qty` checks risk overselling multi-stock items by ignoring active holds. | Defined `stock_quantity` unambiguously as physical on-hand sellable stock (never decremented while merely `'held'`), scoped `uq_one_active_hold_per_one_of_one` strictly to `is_one_of_one = true`, and enforced atomic `remaining_stock = stock_quantity - SUM(active, unexpired held)` under `SELECT ... FOR UPDATE`. |
| **5** | **Cross-Order Foreign Key Spoofing** | `thrift_return_requests(order_id, order_item_id)`, `payments(order_id/custom_request_id, agreement_version_id, payment_schedule_item_id)` lacked composite foreign keys, allowing a row to point to an item/schedule from a *different* parent order or agreement. | Added composite `UNIQUE` keys and composite `FOREIGN KEY` constraints on `order_items(id, order_id)`, `payment_schedule_items(id, agreement_version_id)`, and trigger/FK checks ensuring `payments.agreement_version_id` matches the parent `order_id` or `custom_request_id`. |
| **6** | **24h Exchange Clock Trigger Dependency** | Computing the 24-hour return/complaint window requires `deliveries.delivered_at` or `deliveries.collected_at`, but `deliveries.status` lacked a distinct `'collected'` state and `orders` could mark `'completed'` without stamping receipt time. | Added `'collected'` to `deliveries.status` and enforced `CHECK` constraints requiring `delivered_at` (for `'delivered'`) or `collected_at` (for `'collected'`) before `orders.status` can reach `'completed'` or returns can be submitted. |
| **7** | **Custom Amendment vs. `in_production` Gate Crash** | If a custom request is already `'in_production'` (`payment_verification_status = 'fully_verified'`) and a post-production amendment increases `agreed_total_minor`, `outstanding_balance_minor > 0` would violate a rigid `CHECK` constraint unless status transitions cleanly. | Documented explicit state rule: confirming a price-increasing amendment on a custom request transitions `status` to `'payment_pending'` (pausing production/delivery progression) until 100% of the new `agreed_total_minor` is verified (`outstanding_balance_minor = 0`). Also excluded `'refunded'`/`'rejected'` rows from `amount_verified_minor`. |
| **8** | **First-Admin Bootstrap Paradox & Execution Privileges** | Seeding `profiles.role = 'admin'` in `seed.sql` fails before `seyontovisode2@gmail.com` creates an `auth.users` row, while unrevoked `SECURITY DEFINER` execution privileges risk unauthorized RPC invocation. | Designed a **one-time, transactional, zero-admin-guarded** `bootstrap_initial_admin()` (`SET search_path = pg_catalog, public, auth`) with `EXECUTE` explicitly **revoked from `PUBLIC`, `anon`, `authenticated`** and granted **only to `service_role`**, promoting `seyontovisode2@gmail.com` only when `email_confirmed_at IS NOT NULL` and logging `admin.bootstrapped` in `admin_audit_logs`. |
| **9** | **Original Listing Snapshot for Misdescribed Complaints** | Previously `order_items` stored only title, size, and price snapshots—meaning later admin edits to `products.description`, `condition_grade`, or `product_images` could alter the advertised details needed to judge a misdescribed-item complaint. | Added immutable purchase-time snapshots (`product_slug_snapshot`, `description_snapshot`, `condition_grade_snapshot`, `garment_measurements_in_snapshot`, `primary_image_path_snapshot`) to `order_items` and bound `original_product_id` + `original_listing_snapshot` onto `thrift_return_requests`. |
| **10** | **24h Expiry Regardless of Negotiation Stage** | Prior `release_expired_reservations()` text mentioned cancelling `pending_whatsapp` orders only, leaving `negotiating`, `agreement_pending`, `agreement_confirmed`, and `payment_pending` unpaid holds ambiguously un-released after 24 hours. | Corrected `release_expired_reservations()` to expire **any** `'held'` reservation at `expires_at <= now()` across all pre-payment states (`pending_whatsapp` through `payment_pending`), rejecting late payment claims (`409 Conflict`). |
| **11** | **Vercel Serverless Expiry Execution** | Serverless Next.js cannot run an internal `setInterval` background worker. | Added `vercel.json` Cron triggering `CRON_SECRET`-protected `/api/internal/cron/release-reservations` plus inline DB expiry checks on read/write paths. |
| **12** | **Phased Roadmap Numbering** | Prior roadmap labeled Decision Sign-Off as Phase 0 and Scaffolding as Phase 1, conflicting with confirmed Phase 0 completion and Phase 1 architecture review. | Corrected roadmap: Phase 0 (Done) → Phase 1 (Current Architecture Review) → Phases 2–6 (Implementation gated on Phase 1 approval). |

---

## 6. Database Schema & Relationships (Proposed Design)

### 6.1 Global Schema Conventions
- **Schema**: `public` in TIANAH EMPIRE's independently owned Supabase PostgreSQL database.
- **Primary Keys**: `uuid DEFAULT gen_random_uuid()`.
- **Currency (NGN Only)**: Monetary columns store integer minor units (**kobo**, `*_minor integer`) paired with `currency text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')`. No floating-point currency columns.
- **No Auto-Invented Quotes/Delivery Fees**: Listed catalog prices exist on `products`; negotiated final prices and WhatsApp-quoted delivery fees remain `NULL` / unconfirmed until recorded in `agreement_versions` and confirmed by the customer.
- **Measurement Units (Inches Only)**: Custom fashion measurements enforce `measurement_unit text NOT NULL DEFAULT 'in' CHECK (measurement_unit = 'in')`.
- **Audit Timestamps**: `timestamptz NOT NULL DEFAULT now()`; `updated_at` maintained by `public.set_updated_at()`.

### 6.2 Entity-Relationship Overview

```text
auth.users ──(1:1)──▶ profiles ──(1:N)──▶ customer_measurements (inches)
                         │
                         ├──(0..1:N)──▶ orders (guest allowed)
                         │                ├──(1:N)──▶ order_items ──(N:1 RESTRICT)──▶ products ◀──(N:1)── categories
                         │                ├──(1:N)──▶ inventory_reservations (24h fixed hold)        └──(1:N)──▶ product_images
                         │                ├──(1:N)──▶ order_access_tokens (SHA-256 guest portal access)
                         │                ├──(1:N)──▶ order_recovery_challenges (WhatsApp OTP recovery)
                         │                ├──(1:N)──▶ thrift_return_requests ──(1:N)──▶ thrift_return_evidence
                         │                └──(1:0..1)──▶ agreements*
                         │
                         └──(1:N)──▶ custom_requests (registration mandatory)
                                          ├──(1:N)──▶ custom_request_attachments
                                          └──(1:0..1)──▶ agreements*

*Exclusive Parent Arc (order_id XOR custom_request_id):
  agreements ──(1:N)──▶ agreement_versions (append-only) ──(1:N)──▶ payment_schedule_items
  payments   (tied to order/custom_request + agreement_version + optional schedule item)
  deliveries (tied to order/custom_request + agreement_version; records delivered_at / collected_at)
  communication_logs (WhatsApp handoffs, negotiation notes, confirmations, expiry, return decisions)
  notification_logs (queued / sent_to_provider / failed / skipped_no_provider delivery attempts)
  admin_audit_logs (immutable actor/action/diff ledger)
```

### 6.3 Tables, Columns, Keys, Constraints & Indexes

#### 1. `profiles`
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

- **Constraints & Indexes**: `idx_profiles_role (role)`; `BEFORE UPDATE` trigger prevents setting `email` or `whatsapp_number` to `NULL` while `profiles.notification_preference` or any non-terminal `custom_requests` row depends on that channel.

#### 2. `customer_measurements`
Saved measurement profiles for registered customers (**inches only**).

| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `customer_id` | `uuid` | `NOT NULL REFERENCES profiles(id) ON DELETE CASCADE` | |
| `label` | `text` | `NOT NULL DEFAULT 'Primary'` | E.g., `"Bridal Fitting"` |
| `measurement_unit` | `text` | `NOT NULL DEFAULT 'in' CHECK (measurement_unit = 'in')` | Inches enforced |
| `measurements_in` | `jsonb` | `NOT NULL` | Bust, waist, hip, shoulder, length, etc. in inches |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |
| `updated_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Indexes**: `idx_customer_measurements_customer (customer_id)`.

#### 3. `categories`, `products`, `product_images`
- **`categories`**: `id (uuid PK)`, `name (text NOT NULL)`, `slug (text NOT NULL UNIQUE)`, `description (text NULL)`, `sort_order (integer DEFAULT 0)`, `is_active (boolean DEFAULT true)`, `created_at`. Index: `idx_categories_active_sort (is_active, sort_order)`.
- **`products`**:
  - `id (uuid PK)`, `category_id (uuid NULL REFERENCES categories(id) ON DELETE SET NULL)`, `title (text NOT NULL)`, `slug (text NOT NULL UNIQUE)`, `description (text NOT NULL)`.
  - `product_type (text NOT NULL CHECK (product_type IN ('thrift', 'ready_to_wear')))`.
  - `condition_grade (text NULL CHECK (condition_grade IN ('new_with_tags', 'mint', 'gently_used', 'vintage_fair')))`.
  - `size_label (text NOT NULL)`, `garment_measurements_in (jsonb NOT NULL DEFAULT '{}'::jsonb)`.
  - `listed_price_minor (integer NOT NULL CHECK (listed_price_minor > 0))`, `currency (text NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN'))`.
  - `is_one_of_one (boolean NOT NULL DEFAULT true)`, `stock_quantity (integer NOT NULL DEFAULT 1 CHECK (stock_quantity >= 0))` — **authoritative physical on-hand sellable stock**. Active `'held'` reservations do **not** decrement `stock_quantity` (avoiding double-counting); `stock_quantity` is decremented atomically only upon 100% payment verification (`verify_payment` converting `'held'` → `'converted'`).
  - `status (text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'active', 'reserved', 'sold', 'archived')))`. For one-of-one items (`is_one_of_one = true`), holding shifts status `'active'` → `'reserved'` (and back to `'active'` upon expiry/release, or `'sold'` upon verified payment). For multi-stock items (`is_one_of_one = false`), `products.status` stays `'active'` while `stock_quantity > 0` and storefront availability computes `remaining_stock = stock_quantity - SUM(active unexpired held)` (transitioning to `'sold'` when `stock_quantity` reaches `0`).
  - `published_at (timestamptz NULL)`, `created_at`, `updated_at`.
  - **Constraints**: `CHECK (product_type <> 'thrift' OR condition_grade IS NOT NULL)`, `CHECK (NOT is_one_of_one OR stock_quantity <= 1)`.
  - **Indexes**: Unique on `slug`; partial `idx_products_active_catalog (category_id, created_at DESC) WHERE status = 'active'`; `idx_products_status (status, updated_at DESC)`.
- **`product_images`**:
  - `id (uuid PK)`, `product_id (uuid NOT NULL REFERENCES products(id) ON DELETE CASCADE)`, `storage_path (text NOT NULL)`, `alt_text (text NULL)`, `sort_order (integer NOT NULL DEFAULT 0)`, `is_primary (boolean NOT NULL DEFAULT false)`, `created_at`.
  - **Indexes**: Partial unique `uq_product_primary_image ON product_images (product_id) WHERE is_primary = true`; `idx_product_images_product (product_id, sort_order)`.

#### 4. `orders`, `order_items`, `inventory_reservations`, `order_access_tokens`

##### `orders` (Guest & Registered Thrift Orders)
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `order_number` | `text` | `NOT NULL UNIQUE` | `TE-ORD-YYYYMMDD-XXXX` |
| `customer_id` | `uuid` | `NULL REFERENCES profiles(id) ON DELETE SET NULL` | Nullable for guest orders |
| `customer_name` | `text` | `NOT NULL` | |
| `customer_email` | `text` | `NULL` | Optional guest notification address |
| `customer_whatsapp` | `text` | `NOT NULL` | Used for WhatsApp coordination & lost-link recovery OTP verification |
| `notification_preference` | `text` | `NOT NULL CHECK (notification_preference IN ('whatsapp_only', 'email_only', 'both'))` | **No SQL default**; customer actively chooses; editable later |
| `requested_fulfilment_preference` | `text` | `NOT NULL DEFAULT 'delivery' CHECK (requested_fulfilment_preference IN ('delivery', 'pickup'))` | Customer preference; confirmed via WhatsApp + agreement |
| `delivery_address` | `jsonb` | `NULL` | Private; **never** sent in `wa.me` URLs |
| `listed_subtotal_minor` | `integer` | `NOT NULL CHECK (listed_subtotal_minor > 0)` | Sum of listed prices at request time |
| `agreed_total_minor` | `integer` | `NULL CHECK (agreed_total_minor IS NULL OR agreed_total_minor >= 0)` | Populated on agreement confirmation (includes agreed delivery fee) |
| `currency` | `text` | `NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')` | |
| `reservation_expires_at` | `timestamptz` | `NOT NULL` | Immutable `created_at + interval '24 hours'` |
| `expired_at` | `timestamptz` | `NULL` | Stamped when auto-released |
| `status` | `text` | `NOT NULL DEFAULT 'pending_whatsapp' CHECK (status IN ('pending_whatsapp', 'negotiating', 'agreement_pending', 'agreement_confirmed', 'payment_pending', 'payment_verified', 'in_fulfilment', 'dispatched', 'ready_for_pickup', 'completed', 'expired', 'cancelled'))` | |
| `whatsapp_handoff_at` | `timestamptz` | `NULL` | Logged only; never proves sent/agreed |
| `returns_policy_acknowledged_at` | `timestamptz` | `NOT NULL` | Proves pre-order display & acknowledgment |
| `customer_notes` | `text` | `NULL` | |
| `admin_notes` | `text` | `NULL` | Internal staff notes |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |
| `updated_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Constraints & Indexes**:
  - `CHECK (status <> 'expired' OR expired_at IS NOT NULL)`
  - `CHECK (reservation_expires_at = created_at + interval '24 hours')`
  - `CHECK (notification_preference <> 'whatsapp_only' OR customer_whatsapp ~ '^\+[1-9][0-9]{7,14}$')` and `CHECK (customer_whatsapp ~ '^\+[1-9][0-9]{7,14}$')` *(valid E.164 WhatsApp number required on all thrift orders for WhatsApp coordination & recovery)*
  - `CHECK (notification_preference NOT IN ('email_only', 'both') OR (customer_email IS NOT NULL AND customer_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'))` *(valid email required when choosing `email_only` or `both`)*
  - `idx_orders_customer (customer_id, created_at DESC)`; `idx_orders_status (status, reservation_expires_at)`.

##### `order_items` (With Immutable Listing Snapshot for Dispute Review)
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `order_id` | `uuid` | `NOT NULL REFERENCES orders(id) ON DELETE CASCADE` | |
| `product_id` | `uuid` | `NOT NULL REFERENCES products(id) ON DELETE RESTRICT` | Canonical original listing reference |
| `product_slug_snapshot` | `text` | `NOT NULL` | Advertised slug at purchase |
| `product_title_snapshot` | `text` | `NOT NULL` | Advertised title at purchase |
| `description_snapshot` | `text` | `NOT NULL` | Advertised description for misdescribed-item review |
| `condition_grade_snapshot` | `text` | `NULL` | Advertised condition grade |
| `size_label_snapshot` | `text` | `NOT NULL` | |
| `garment_measurements_in_snapshot` | `jsonb` | `NOT NULL DEFAULT '{}'::jsonb` | Advertised flat dimensions |
| `primary_image_path_snapshot` | `text` | `NULL` | Primary listing image path at purchase |
| `listed_unit_price_minor_snapshot` | `integer` | `NOT NULL CHECK (listed_unit_price_minor_snapshot > 0)` | |
| `quantity` | `integer` | `NOT NULL CHECK (quantity > 0)` | |
| `listed_line_total_minor` | `integer` | `NOT NULL CHECK (listed_line_total_minor = listed_unit_price_minor_snapshot * quantity)` | |

- **Constraints**: `UNIQUE (order_id, product_id)`; `UNIQUE (id, order_id)` *(supports composite FK from `thrift_return_requests`)*.

##### `inventory_reservations` (Strict Non-Extendable 24-Hour Holds)
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `order_id` | `uuid` | `NOT NULL REFERENCES orders(id) ON DELETE CASCADE` | |
| `product_id` | `uuid` | `NOT NULL REFERENCES products(id) ON DELETE CASCADE` | |
| `is_one_of_one` | `boolean` | `NOT NULL` | Copied from `products.is_one_of_one` |
| `quantity` | `integer` | `NOT NULL CHECK (quantity > 0)` | `1` for one-of-one items |
| `status` | `text` | `NOT NULL DEFAULT 'held' CHECK (status IN ('held', 'converted', 'released', 'expired'))` | Terminal states locked by trigger |
| `expires_at` | `timestamptz` | `NOT NULL` | Immutable `created_at + interval '24 hours'` |
| `expired_at` | `timestamptz` | `NULL` | |
| `expiry_notified_at` | `timestamptz` | `NULL` | |
| `resolved_at` | `timestamptz` | `NULL` | |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Constraints & Indexes**:
  - `UNIQUE (order_id, product_id)`.
  - `CHECK (expires_at = created_at + interval '24 hours')`.
  - `CHECK (NOT is_one_of_one OR quantity = 1)`.
  - `CHECK (status <> 'expired' OR (expired_at IS NOT NULL AND resolved_at IS NOT NULL))`.
  - Partial unique index `uq_one_active_hold_per_one_of_one ON inventory_reservations (product_id) WHERE status = 'held' AND is_one_of_one = true` *(preserves strict one-of-one item concurrency without blocking concurrent multi-stock reservations)*.
  - Covering/lookup index `idx_reservations_product_held_active ON inventory_reservations (product_id, expires_at) INCLUDE (quantity) WHERE status = 'held'` *(supports fast atomic aggregation of unexpired held quantities per product)*.
  - Partial index `idx_reservations_held_expiry (expires_at) WHERE status = 'held'`.
- **Authoritative Allocation Formula**:
  - `remaining_stock = products.stock_quantity - COALESCE((SELECT SUM(quantity) FROM inventory_reservations WHERE product_id = $1 AND status = 'held' AND expires_at > now()), 0)`
  - Every reservation requires `requested_quantity <= remaining_stock` under an exclusive `SELECT ... FOR UPDATE` row lock on `products`. Because `products.stock_quantity` holds physical on-hand sellable stock and is never decremented until `'converted'` payment verification, held quantities are counted once and expired holds (`expires_at <= now()`) stop consuming stock immediately.

##### `order_access_tokens` (Secure Guest Order Tracking, Confirmation & Return Intake)
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `order_id` | `uuid` | `NOT NULL REFERENCES orders(id) ON DELETE CASCADE` | Guest order portal & confirmation access |
| `token_hash` | `text` | `NOT NULL UNIQUE` | SHA-256 of CSPRNG 256-bit token |
| `scope` | `text` | `NOT NULL DEFAULT 'order_portal' CHECK (scope IN ('order_portal', 'agreement_review'))` | `order_portal` permits tracking, claims & 24h returns; `agreement_review` is scoped to quote review |
| `expires_at` | `timestamptz` | `NOT NULL` | Portal tokens allow post-delivery 24h return window; review tokens expire on order/version finality |
| `revoked_at` | `timestamptz` | `NULL` | |
| `last_used_at` | `timestamptz` | `NULL` | |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Indexes**: `idx_order_access_tokens_order (order_id, scope)`.

##### `order_recovery_challenges` (Guest Lost-Link OTP Verification)
| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `order_id` | `uuid` | `NOT NULL REFERENCES orders(id) ON DELETE CASCADE` | |
| `whatsapp_number_hash` | `text` | `NOT NULL` | SHA-256 of normalized E.164 WhatsApp number verified against `orders.customer_whatsapp` |
| `otp_hash` | `text` | `NOT NULL` | SHA-256 of single-use 6-digit / CSPRNG verification code |
| `attempt_count` | `integer` | `NOT NULL DEFAULT 0 CHECK (attempt_count >= 0 AND attempt_count <= 5)` | Locked after 5 failed checks |
| `expires_at` | `timestamptz` | `NOT NULL` | 10-minute TTL |
| `consumed_at` | `timestamptz` | `NULL` | Single-use atomic marker preventing replay |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Indexes**: `idx_order_recovery_order (order_id, created_at DESC)`.

#### 5. `custom_requests` & `custom_request_attachments` (Mandatory Registration, Inches Only)

| Column | Type | Constraints | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `uuid` | `PRIMARY KEY DEFAULT gen_random_uuid()` | |
| `request_number` | `text` | `NOT NULL UNIQUE` | `TE-CUS-YYYYMMDD-XXXX` |
| `customer_id` | `uuid` | `NOT NULL REFERENCES profiles(id) ON DELETE RESTRICT` | **Registration mandatory** |
| `saved_measurement_id` | `uuid` | `NULL REFERENCES customer_measurements(id) ON DELETE SET NULL` | Optional origin profile |
| `notification_preference` | `text` | `NOT NULL CHECK (notification_preference IN ('whatsapp_only', 'email_only', 'both'))` | **No SQL default**; editable via `/account` |
| `service_type` | `text` | `NOT NULL CHECK (service_type IN ('custom_dressmaking', 'pattern_drafting'))` | |
| `deliverable_type` | `text` | `NOT NULL CHECK (deliverable_type IN ('physical_garment', 'digital_pattern', 'physical_pattern', 'digital_and_physical_pattern'))` | Digital & physical pattern deliverables |
| `garment_type` | `text` | `NOT NULL` | |
| `style_notes` | `text` | `NOT NULL` | |
| `fabric_notes` | `text` | `NULL` | |
| `measurement_unit` | `text` | `NOT NULL DEFAULT 'in' CHECK (measurement_unit = 'in')` | **Inches enforced** |
| `measurements_in` | `jsonb` | `NOT NULL` | Immutable request-time snapshot; **never** in `wa.me` URLs |
| `desired_date` | `date` | `NULL` | |
| `agreed_total_minor` | `integer` | `NULL CHECK (agreed_total_minor IS NULL OR agreed_total_minor >= 0)` | Includes agreed delivery fee |
| `amount_verified_minor` | `integer` | `NOT NULL DEFAULT 0 CHECK (amount_verified_minor >= 0)` | Sum of `payments` where `status = 'verified'` |
| `outstanding_balance_minor` | `integer` | `NOT NULL DEFAULT 0 CHECK (outstanding_balance_minor >= 0)` | `GREATEST(COALESCE(agreed_total_minor, 0) - amount_verified_minor, 0)` |
| `payment_verification_status` | `text` | `NOT NULL DEFAULT 'unpaid' CHECK (payment_verification_status IN ('unpaid', 'partially_verified', 'fully_verified'))` | Must be `'fully_verified'` before production |
| `next_payment_deadline` | `date` | `NULL` | Next unpaid milestone due date |
| `currency` | `text` | `NOT NULL DEFAULT 'NGN' CHECK (currency = 'NGN')` | |
| `status` | `text` | `NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted', 'negotiating', 'agreement_pending', 'agreement_confirmed', 'payment_pending', 'in_production', 'fitting_ready', 'ready_for_delivery', 'completed', 'declined', 'cancelled'))` | |
| `admin_notes` | `text` | `NULL` | |
| `created_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |
| `updated_at` | `timestamptz` | `NOT NULL DEFAULT now()` | |

- **Constraints**:
  - `CHECK (service_type <> 'custom_dressmaking' OR deliverable_type = 'physical_garment')`
  - `CHECK (service_type <> 'pattern_drafting' OR deliverable_type IN ('digital_pattern', 'physical_pattern', 'digital_and_physical_pattern'))`
  - `CHECK (status NOT IN ('in_production', 'fitting_ready', 'ready_for_delivery', 'completed') OR (agreed_total_minor IS NOT NULL AND amount_verified_minor >= agreed_total_minor AND outstanding_balance_minor = 0 AND payment_verification_status = 'fully_verified'))` — **100% Verified Payment Production Gate**.
- **Notification Contact Validation Across `custom_requests` and `profiles` (No Redundant Columns Needed)**:
  - Because `custom_requests.customer_id` is mandatory (`NOT NULL REFERENCES profiles(id)`), authoritative contact methods (`whatsapp_number` and `email`) live on `profiles` as the single customer contact source of truth rather than duplicating contact columns onto `custom_requests`.
  - **Uniform Business Rule** (identical across `orders` and `custom_requests`, with **no default** `notification_preference` in UI or SQL):
    - `whatsapp_only`: requires a valid E.164 `whatsapp_number` (`^\+[1-9][0-9]{7,14}$`).
    - `email_only`: requires a valid `email` (`^[^@\s]+@[^@\s]+\.[^@\s]+$`).
    - `both`: requires **both** a valid E.164 `whatsapp_number` and a valid `email`.
  - **Atomic Database + Server Enforcement**:
    1. `POST /api/custom-requests` validates the active preference and contact inputs with Zod, then executes atomic RPC `public.create_custom_request(...)` which locks the customer's `profiles` row (`SELECT ... FOR UPDATE`), optionally persists newly supplied/verified `whatsapp_number`/`email` onto `profiles`, and verifies the required contact fields prior to inserting `custom_requests`.
    2. A `BEFORE INSERT OR UPDATE OF notification_preference, customer_id` trigger on `custom_requests` (`validate_custom_request_notification_contact()`) validates the referenced `profiles` row inside PostgreSQL (blocking direct or out-of-band writes with missing/invalid contact data).
    3. A companion `BEFORE UPDATE OF email, whatsapp_number, notification_preference` trigger on `profiles` validates contact formats and **blocks** clearing `email` or `whatsapp_number` to `NULL` while `profiles.notification_preference` or any non-terminal `custom_requests` row (`status NOT IN ('completed', 'declined', 'cancelled')`) depends on that channel.
    4. Valid later updates to `profiles.email` or `profiles.whatsapp_number` automatically apply to subsequent notifications without stale per-request duplicates, while RLS keeps all contact fields private (`customer_id = auth.uid() OR is_admin()`).
- **`custom_request_attachments`**: `id`, `custom_request_id (FK CASCADE)`, `storage_path`, `file_type`, `file_size_bytes (> 0)`, `uploaded_by (FK profiles)`, `created_at`.

#### 6. `agreements`, `agreement_versions` & `payment_schedule_items`

- **`agreements`**: `id (uuid PK)`, `order_id (uuid NULL UNIQUE FK orders)`, `custom_request_id (uuid NULL UNIQUE FK custom_requests)`, `current_version_id (uuid NULL DEFERRABLE FK agreement_versions)`, `status ('pending_customer_confirmation' | 'confirmed' | 'declined' | 'superseded' | 'expired' | 'cancelled')`, `created_at`, `updated_at`. Constraint: `order_id` XOR `custom_request_id`.
- **`agreement_versions`** (Append-Only Immutable Quote & Amendment History):
  - `id (uuid PK)`, `agreement_id (uuid NOT NULL FK agreements ON DELETE CASCADE)`, `version_number (integer >= 1)`, `quote_kind ('original' | 'revised' | 'amendment')`.
  - `base_price_minor (>= 0)`, `additional_charges_minor (>= 0)`, `amendment_fee_minor (>= 0)`, `delivery_fee_minor (>= 0)`, `total_agreed_minor (= sum of all 4)`, `currency ('NGN')`.
  - `payment_arrangement ('full_upfront' | 'deposit_and_balance' | 'instalments')`, `payment_deadline (date NULL)`.
  - `fulfilment_method ('delivery' | 'pickup' | 'digital_delivery' | 'digital_and_physical')`, `expected_fulfilment_date (date NOT NULL)`.
  - `agreed_terms_summary (text NOT NULL)`, `revision_reason (text NULL)`, `charge_breakdown (jsonb DEFAULT '[]')`.
  - `created_by_admin_id (uuid NOT NULL FK profiles)`, `created_at`.
  - `customer_decision ('pending' | 'confirmed' | 'declined' | 'superseded')`, `confirmed_by_customer_id (uuid NULL FK profiles)`, `confirmed_via ('authenticated_portal' | 'secure_guest_link' NULL)`, `customer_decided_at (timestamptz NULL)`, `customer_decision_note (text NULL)`.
  - **Immutability**: `UNIQUE (agreement_id, version_number)`; `CHECK (version_number = 1 OR revision_reason IS NOT NULL)`; `BEFORE UPDATE` trigger prevents modifying any financial/term/creator field and freezes the row permanently once `customer_decision <> 'pending'`.
- **`payment_schedule_items`**:
  - `id (uuid PK)`, `agreement_version_id (uuid NOT NULL FK agreement_versions ON DELETE CASCADE)`, `installment_number (integer >= 1)`, `label (text NOT NULL)`, `amount_minor (integer > 0)`, `currency ('NGN')`, `due_date (date NOT NULL)`, `created_at`.
  - **Constraints**: `UNIQUE (agreement_version_id, installment_number)`, `UNIQUE (id, agreement_version_id)` *(for composite FK from `payments`)*. Trigger/RPC enforces sum of `amount_minor` equals `agreement_versions.total_agreed_minor` for custom fashion schedules.

#### 7. `payments` & `deliveries`

- **`payments`**:
  - `id (uuid PK)`, `order_id (uuid NULL FK orders)`, `custom_request_id (uuid NULL FK custom_requests)`, `agreement_version_id (uuid NOT NULL FK agreement_versions)`, `payment_schedule_item_id (uuid NULL)`.
  - `payment_type ('full' | 'deposit' | 'instalment' | 'balance' | 'amendment_extra')`, `method ('bank_transfer' | 'manual_studio_prepayment')` *(pay-on-pickup and pay-on-delivery are strictly prohibited)*.
  - `amount_minor (integer > 0)`, `currency ('NGN')`.
  - `status ('claimed' | 'proof_submitted' | 'verified' | 'rejected' | 'refunded')`.
  - `customer_claim_reference (text NULL)`, `proof_storage_path (text NULL)`, `recorded_by_admin_id (uuid NULL FK profiles)` *(set when admin attaches WhatsApp-received evidence)*.
  - `verified_by_admin_id (uuid NULL FK profiles)`, `verified_at (timestamptz NULL)`, `verification_note (text NULL)`, `created_at`, `updated_at`.
  - **Constraints**:
    - `order_id` XOR `custom_request_id`.
    - `CHECK (order_id IS NULL OR payment_type = 'full')` *(thrift orders permit 100% full payment only; no partial-payment exceptions)*.
    - Composite `FOREIGN KEY (payment_schedule_item_id, agreement_version_id) REFERENCES payment_schedule_items(id, agreement_version_id)`.
    - Trigger verifies `agreement_version_id` belongs to the same `order_id` or `custom_request_id`, and for thrift orders enforces `amount_minor = agreed_total_minor` and rejects claims/verifications on expired orders.
    - `CHECK (status <> 'verified' OR (verified_by_admin_id IS NOT NULL AND verified_at IS NOT NULL))` + trigger verifying `verified_by_admin_id` has `role = 'admin'`.

- **`deliveries`**:
  - `id (uuid PK)`, `order_id (uuid NULL FK orders)`, `custom_request_id (uuid NULL FK custom_requests)`, `agreement_version_id (uuid NOT NULL FK agreement_versions)`.
  - `fulfilment_method ('delivery' | 'pickup' | 'digital_delivery' | 'digital_and_physical')`.
  - `status ('pending' | 'preparing' | 'ready_for_pickup' | 'dispatched' | 'digital_delivered' | 'delivered' | 'collected' | 'failed')`.
  - `courier_name (text NULL)`, `tracking_reference (text NULL)`, `digital_asset_storage_path (text NULL)`.
  - `dispatched_at`, `delivered_at`, `collected_at`, `updated_by_admin_id (FK profiles)`, `created_at`, `updated_at`.
  - **Constraints**: `order_id` XOR `custom_request_id`; `CHECK (status <> 'delivered' OR delivered_at IS NOT NULL)`; `CHECK (status <> 'collected' OR collected_at IS NOT NULL)`. Transition to `'ready_for_pickup'`, `'dispatched'`, `'delivered'`, or `'collected'` on thrift orders is blocked unless payment is `verified`.

#### 8. `thrift_return_requests` & `thrift_return_evidence`

- **`thrift_return_requests`**:
  - `id (uuid PK)`, `request_number (text NOT NULL UNIQUE)`, `order_id (uuid NOT NULL FK orders ON DELETE RESTRICT)`, `order_item_id (uuid NULL)` *(required `NOT NULL` for all item-level exchanges and misdescribed-item complaints)*.
  - `original_product_id (uuid NULL FK products ON DELETE RESTRICT)`, `original_listing_snapshot (jsonb NOT NULL DEFAULT '{}'::jsonb)`.
  - `customer_id (uuid NULL FK profiles)`, `customer_name`, `customer_whatsapp`.
  - `claim_category ('change_of_mind' | 'general_exchange' | 'significantly_different_from_description')`.
  - `request_type ('return' | 'exchange' | 'refund_exception' | 'misdescribed_item')`.
  - `requested_resolution ('exchange' | 'refund' | 'owner_determination' NULL)`, `customer_reason (text NOT NULL)`.
  - `delivered_or_collected_at (timestamptz NOT NULL)`, `exchange_deadline_at (timestamptz NOT NULL)`, `submitted_within_24h (boolean NOT NULL)`, `is_late_submission (boolean NOT NULL DEFAULT false)`.
  - `evidence_count (integer NOT NULL DEFAULT 0 CHECK (evidence_count >= 0))`.
  - `status ('submitted' | 'under_review' | 'approved_exchange' | 'approved_refund_exception' | 'approved_misdescribed_exchange' | 'approved_misdescribed_refund' | 'declined' | 'completed_externally' | 'cancelled')`.
  - `returned_item_condition_notes (text NULL)`, `exchange_replacement_product_id (uuid NULL FK products)`, `decision_reason (text NULL)`, `approved_amount_minor (integer NULL CHECK (approved_amount_minor IS NULL OR approved_amount_minor > 0))`, `currency ('NGN')`.
  - `decided_by_admin_id (uuid NULL FK profiles)`, `decided_at`, `completed_externally_at`, `external_handling_note`, `created_at`, `updated_at`.
  - **Constraints**:
    - Composite `FOREIGN KEY (order_item_id, order_id) REFERENCES order_items(id, order_id)` *(prevents cross-order item spoofing)*.
    - `CHECK (claim_category NOT IN ('general_exchange', 'significantly_different_from_description') AND request_type NOT IN ('exchange', 'misdescribed_item') OR order_item_id IS NOT NULL)` *(requires `order_item_id` on all item-level exchanges and misdescribed-item complaints)*.
    - `CHECK (exchange_deadline_at = delivered_or_collected_at + interval '24 hours')`; `CHECK (is_late_submission = NOT submitted_within_24h)`.
    - `CHECK (claim_category <> 'significantly_different_from_description' OR (request_type = 'misdescribed_item' AND order_item_id IS NOT NULL AND original_product_id IS NOT NULL))`.
    - `CHECK ((request_type NOT IN ('exchange', 'misdescribed_item') AND claim_category <> 'significantly_different_from_description') OR evidence_count >= 1)`.
    - `CHECK (status NOT IN ('approved_exchange', 'approved_refund_exception', 'approved_misdescribed_exchange', 'approved_misdescribed_refund', 'declined', 'completed_externally') OR (decided_by_admin_id IS NOT NULL AND decided_at IS NOT NULL AND decision_reason IS NOT NULL))`.
    - `CHECK (status NOT IN ('approved_refund_exception', 'approved_misdescribed_refund') OR approved_amount_minor IS NOT NULL)`.
    - `CHECK (status NOT IN ('submitted', 'under_review', 'approved_exchange', 'approved_misdescribed_exchange', 'declined', 'cancelled') OR approved_amount_minor IS NULL)`.
- **`thrift_return_evidence`**: `id`, `return_request_id (FK CASCADE)`, `order_id (FK orders)`, `storage_path (UNIQUE)`, `mime_type ('image/jpeg' | 'image/png' | 'image/webp')`, `file_size_bytes (> 0)`, `uploaded_by_profile_id (FK profiles NULL)`, `created_at`.

#### 9. `communication_logs`, `notification_logs` & `admin_audit_logs`
- **`communication_logs`**: `id`, `order_id (FK NULL)`, `custom_request_id (FK NULL)`, `channel ('whatsapp' | 'website_portal' | 'internal_note')`, `event_type`, `summary`, `actor_profile_id (FK NULL)`, `created_at`. Constraint: `order_id` XOR `custom_request_id`. Append-only.
- **`notification_logs`**: `id`, `order_id (FK NULL)`, `custom_request_id (FK NULL)`, `profile_id (FK NULL)`, `channel ('whatsapp' | 'email')`, `event_type`, `attempt_status ('queued' | 'sent_to_provider' | 'failed' | 'skipped_no_provider')`, `provider_name (text NULL)`, `provider_message_id (text NULL)`, `error_message (text NULL)`, `attempted_at (timestamptz NOT NULL DEFAULT now())` *(never claims delivery completion merely from an attempt)*.
- **`admin_audit_logs`**: `id`, `actor_id (FK profiles RESTRICT)`, `action`, `entity_type`, `entity_id`, `changes (jsonb)`, `created_at`. Append-only.

### 6.4 Proposed Atomic PostgreSQL Functions (RPCs & Triggers)
1. `public.is_admin() RETURNS boolean` (`SECURITY DEFINER`, `STABLE`, `SET search_path = pg_catalog, public`).
2. `public.prevent_role_escalation()`: `BEFORE UPDATE` trigger on `profiles` denying any role change unless `auth.role() = 'service_role'` OR `public.is_admin()`.
3. `public.bootstrap_initial_admin()` (`SECURITY DEFINER`, `SET search_path = pg_catalog, public, auth`):
   - **Strict Privilege Isolation**: `REVOKE ALL ON FUNCTION public.bootstrap_initial_admin() FROM PUBLIC, anon, authenticated;` and `GRANT EXECUTE ON FUNCTION public.bootstrap_initial_admin() TO service_role;` (see Section 7.1).
   - Executes atomically in a single transaction (acquiring a transaction advisory lock `pg_advisory_xact_lock(...)`), verifies `EXISTS` in `auth.users` for `lower(email) = 'seyontovisode2@gmail.com'` with `email_confirmed_at IS NOT NULL`, verifies **zero admins currently exist** (`NOT EXISTS (SELECT 1 FROM public.profiles WHERE role = 'admin')`), updates `profiles.role = 'admin'`, and inserts `admin.bootstrapped` into `admin_audit_logs`. Permanently self-locks afterward; unauthorized or repeat calls fail without granting privileges.
4. `public.grant_admin_role(target_profile_id uuid, reason text)`: (`SECURITY DEFINER`, `SET search_path = pg_catalog, public`, `REVOKE ALL ... FROM PUBLIC`, `GRANT EXECUTE TO authenticated` gated internally by `public.is_admin()`). Audited procedure for existing verified administrators to grant subsequent staff admin privileges.
5. `public.create_order_with_reservation(...)`:
   - Runs in a single atomic transaction for every requested line item (sorted by `product_id` to prevent multi-item deadlocks):
     1. **Row Lock**: Locks `products` (`SELECT * FROM public.products WHERE id = $1 FOR UPDATE`)—the mandatory locking strategy shared by every stock-changing and reservation operation.
     2. **Product Eligibility**: Rechecks `status = 'active'` and `stock_quantity > 0`.
     3. **Sweep / Exclude Expired Holds**: Releases any overdue holds on that `product_id` (`status = 'held' AND expires_at <= now()`) to `'expired'` (stamping `expired_at = now()`, `resolved_at = now()`) and strictly excludes expired holds from active consumption.
     4. **Aggregate Committed Holds**: Calculates `committed_held_qty = COALESCE(SUM(quantity), 0)` across remaining `inventory_reservations` (`WHERE product_id = $1 AND status = 'held' AND expires_at > now()`).
     5. **Remaining Stock Check**: Computes `remaining_stock = products.stock_quantity - committed_held_qty` and rejects with `409 Conflict` if `requested_quantity > remaining_stock` (or if `is_one_of_one` is already held, backed by `uq_one_active_hold_per_one_of_one`).
     6. **Notification & Policy Validation**: Validates explicit `notification_preference` (no default), valid E.164 `customer_whatsapp`, valid `customer_email` when `email_only` or `both`, and `returns_policy_acknowledged_at`.
     7. **Atomic Persistence**: Inserts `orders` (`pending_whatsapp`), `order_items` (full listing snapshots), `inventory_reservations` (`status = 'held'`, `is_one_of_one`, `quantity`, `expires_at = created_at + 24h`)—leaving `products.stock_quantity` untouched until verified payment conversion, setting `products.status = 'reserved'` only for `is_one_of_one = true`—and `order_access_tokens` (SHA-256 hash).
6. `public.create_custom_request(...)` & Contact-Validation Triggers:
   - Locks `profiles` (`WHERE id = auth.uid() FOR UPDATE`), optionally persists provided `whatsapp_number`/`email` onto `profiles`, validates `notification_preference` (**no default**; `whatsapp_only` -> valid E.164 WhatsApp, `email_only` -> valid email, `both` -> both valid), enforces inches (`'in'`), inserts `custom_requests` + attachments, and pairs with `BEFORE INSERT OR UPDATE` triggers on `custom_requests` and `profiles`.
7. `public.update_product_stock(...)` (Admin Inventory Adjustment): Locks `products` (`FOR UPDATE`) using the same lock strategy, aggregates active unexpired `'held'` reservations, and prevents setting `stock_quantity` below `committed_held_qty` (while adjusting `status` consistently for `0` vs `> 0` physical stock).
8. `public.record_agreement_version(...)`: Admin-only creation of sequential `agreement_versions` + `payment_schedule_items`, rejecting expired thrift orders.
9. `public.confirm_agreement_version(...)`: Validates owner or active/non-revoked `order_access_tokens`, rejects expired holds, updates `orders.agreed_total_minor` or recalculates `custom_requests` balances (`outstanding_balance_minor`, `payment_verification_status`, transitioning back to `payment_pending` if an amendment raises total above verified amount).
10. `public.verify_payment(...)`: Admin-only verification (`payments.status = 'verified'`). For thrift orders, locks `products` (`FOR UPDATE`) in canonical order before `inventory_reservations` (`FOR UPDATE`), rejects expired orders (`expires_at <= now()`), enforces 100% full agreed total (no partial-payment exceptions), marks `inventory_reservations.status = 'converted'` (`resolved_at = now()`), decrements `products.stock_quantity = products.stock_quantity - reservation.quantity` (avoiding double-counting), and transitions `products.status = 'sold'` when `stock_quantity = 0` (leaving `'active'` if remaining multi-stock > 0). For custom fashion, recomputes `amount_verified_minor` & `outstanding_balance_minor`, unlocking `in_production` only at 100% (`fully_verified`).
11. `public.release_expired_reservations()`: Locks eligible expired holds (`expires_at <= now()`) alongside parent `products` (`FOR UPDATE` in consistent product-ID order), stamps `inventory_reservations.status = 'expired'`, `expired_at = now()`, `resolved_at = now()`, marks unpaid orders (`pending_whatsapp` through `payment_pending`) and pending agreements `'expired'`, restores `products.status = 'active'` for one-of-one items (without erroneously adding back to `stock_quantity`, since holds never decremented `stock_quantity`), and logs `reservation_expired` to `communication_logs` + queues `notification_logs`.
12. `public.submit_thrift_return_request(...)` & `public.decide_thrift_return_request(...)`: Enforces order ownership, `deliveries.delivered_at` / `collected_at` + 24h deadline computation, mandatory `order_item_id` for exchanges & misdescribed-item claims, >=1 photo, immutable original listing snapshot binding, and admin-only owner resolutions without automatic refunds or automatic restocking.

---

## 7. Security, RLS, Storage & Environment Architecture

### 7.1 Role Trust Boundaries & Mandatory Guards
- **Public Registration Never Grants Admin**: Signup trigger (`handle_new_user`) forces `profiles.role = 'customer'`. Customers cannot alter `role` via RLS `WITH CHECK` or `prevent_role_escalation` trigger.
- **First Admin Bootstrap (`seyontovisode2@gmail.com`) — Explicit Database Execution Permissions**:
  - `bootstrap_initial_admin()` uses `SECURITY DEFINER` strictly as needed to read `auth.users.email_confirmed_at`, promote the initial admin row, and append to `admin_audit_logs`, with `SET search_path = pg_catalog, public, auth`.
  - In Supabase PostgreSQL, default `EXECUTE` privileges on functions in `public` are inherited by `PUBLIC` (and thus exposed to `anon` and `authenticated` via PostgREST `/rest/v1/rpc/*`). Therefore, the migration **must** explicitly revoke public/client execution and grant exclusively to `service_role`:
    ```sql
    -- Illustrative documentation pattern only (no SQL executed in Phase 1)
    REVOKE ALL ON FUNCTION public.bootstrap_initial_admin() FROM PUBLIC, anon, authenticated;
    GRANT EXECUTE ON FUNCTION public.bootstrap_initial_admin() TO service_role;
    ```
  - **Deployment Safety on Vercel + Supabase**: `SUPABASE_SECRET_KEY` exists exclusively in server-only runtime configuration (`src/lib/supabase/admin.ts` beginning with `import "server-only";`). No browser client can invoke `bootstrap_initial_admin()`. Inside the transaction, the function acquires an advisory lock, confirms `lower(email) = 'seyontovisode2@gmail.com'` AND `email_confirmed_at IS NOT NULL` AND `COUNT(*) FROM public.profiles WHERE role = 'admin' = 0`, updates `role = 'admin'`, writes `admin.bootstrapped` to `admin_audit_logs`, and self-locks permanently—failing cleanly without privilege changes on unauthorized or repeat attempts. Subsequent admin promotions require `public.grant_admin_role(...)`.
- **Secret Key & Credential Isolation**: `SUPABASE_SECRET_KEY`, `CRON_SECRET`, and `GUEST_SESSION_SECRET` live exclusively in server-only environment variables (`import "server-only"`), never `NEXT_PUBLIC_*`, never client bundles, never logs.
- **Payments & Decisions**: Customer claims (`claimed` / `proof_submitted`) never verify payments; only `public.is_admin()` can verify payments or decide returns/complaints.
- **Contact Data Privacy**: Customer WhatsApp numbers and email addresses on `orders` and `profiles` are protected by owner/admin RLS (`customer_id = auth.uid() OR is_admin()`, or verified guest session) and never placed in `wa.me` query strings.

#### 7.1.1 Guest Session Security & Lost-Link Recovery Architecture
1. **Immediate Access & Token Storage**: At guest order creation, a 256-bit CSPRNG token is generated; only its SHA-256 hash (`token_hash`) is persisted in `order_access_tokens` (`scope = 'order_portal'`). The raw link is shown once on-screen (and emailed if `customer_email` is provided and an email provider is configured); permanent tokens are **never** sent in WhatsApp URLs.
2. **Cookie Signing & Attributes**: Visiting `/orders/access` or `/agreements/review/[token]` exchanges the raw token for a signed session cookie containing `{ orderId, tokenId, exp }`, signed with **HMAC-SHA256 using `GUEST_SESSION_SECRET`** and verified with constant-time comparison (`crypto.timingSafeEqual`). Required attributes: `HttpOnly`, `Secure` (production HTTPS), `SameSite=Lax`, `Path=/`, bounded expiration (max 24h rolling while order is active, extending through the 24h post-delivery/collection return window for paid orders).
3. **Database Revocation & Expiry Checks**: Every protected guest route verifies BOTH the HMAC cookie signature/expiration AND queries `order_access_tokens` (`id = tokenId AND order_id = orderId AND revoked_at IS NULL AND expires_at > now()`) so revoking a token immediately kills active cookies.
4. **Lost-Link OTP Recovery (`/orders/recover`)**:
   - Guest enters `order_number` + registered WhatsApp number; server checks match internally **without** revealing private order details prior to verification.
   - Server issues a single-use `order_recovery_challenges` code (`otp_hash` SHA-256, 10-minute TTL, max 5 attempts) delivered through an approved WhatsApp/OTP mechanism *(provider not yet selected—see Section 11)*.
   - On OTP match, `consumed_at` is atomically stamped (preventing replay), prior compromised `order_access_tokens` for that order may be revoked, and a fresh `order_access_tokens` + `HttpOnly` session cookie is issued.

### 7.2 Proposed RLS Policy Matrix (`ENABLE ROW LEVEL SECURITY` on All Tables)

| Table | `SELECT` | `INSERT` | `UPDATE` | `DELETE` |
| :--- | :--- | :--- | :--- | :--- |
| `profiles` | `id = auth.uid() OR is_admin()` | `id = auth.uid() AND role = 'customer'` | `id = auth.uid()` (role locked) OR `is_admin()` | `service_role` only |
| `customer_measurements` | `customer_id = auth.uid() OR is_admin()` | `customer_id = auth.uid()` | `customer_id = auth.uid()` | `customer_id = auth.uid()` |
| `categories` | `is_active = true OR is_admin()` | `is_admin()` | `is_admin()` | `is_admin()` |
| `products` | `status IN ('active','reserved') OR is_admin()` | `is_admin()` | `is_admin()` | `is_admin()` |
| `product_images` | Parent product visible OR `is_admin()` | `is_admin()` | `is_admin()` | `is_admin()` |
| `orders` | `customer_id = auth.uid() OR is_admin()` *(guest via verified server session)* | Server/RPC only | `is_admin()` *(or validated server endpoint updating `notification_preference` only)* | Denied |
| `order_items` | Parent `orders` visible OR `is_admin()` | Server/RPC only | Denied | Denied |
| `inventory_reservations` | `is_admin()` | Server/RPC only | System/RPC only | Denied |
| `order_access_tokens` | Denied to browser clients (`service_role` only) | Server only | Server only | Denied |
| `order_recovery_challenges` | Denied to browser clients (`service_role` only) | Server only | Server only | Denied |
| `custom_requests` | `customer_id = auth.uid() OR is_admin()` | `customer_id = auth.uid()` via server route | `is_admin()` *(or owner updating `notification_preference` via server route)* | Denied |
| `custom_request_attachments` | Parent owned by `auth.uid()` OR `is_admin()` | Owner via server route | Denied | `is_admin()` |
| `agreements` | Parent owned by `auth.uid()` OR `is_admin()` | `is_admin()` | `is_admin()` / confirmation RPC | Denied |
| `agreement_versions` | Parent visible OR `is_admin()` | `is_admin()` | Confirmation RPC only (terms frozen) | Denied |
| `payment_schedule_items` | Parent visible OR `is_admin()` | `is_admin()` | Denied | Denied |
| `payments` | Parent owned by `auth.uid()` OR `is_admin()` | Server route (`claimed`/`proof_submitted`) OR `is_admin()` | **`is_admin()` ONLY** | Denied |
| `deliveries` | Parent owned by `auth.uid()` OR `is_admin()` | `is_admin()` | `is_admin()` | Denied |
| `thrift_return_requests` | Parent owned by `auth.uid()` OR `is_admin()` *(guest via server session)* | `submit_thrift_return_request` only | **`is_admin()` ONLY** | Denied |
| `thrift_return_evidence` | Parent owned by `auth.uid()` OR `is_admin()` *(guest via server session)* | `submit_thrift_return_request` only | Denied | `is_admin()` |
| `communication_logs` | `is_admin()` OR (owned & `channel <> 'internal_note'`) | `is_admin()` / server logger | Denied | Denied |
| `notification_logs` | `is_admin()` OR parent owned by `auth.uid()` *(non-internal summary)* | Server/cron logger only | Server/cron status updates only | Denied |
| `admin_audit_logs` | `is_admin()` | Server/trigger only | Denied | Denied |

### 7.3 Supabase Storage Architecture (Consistent Signed-URL Private Model)

All four private buckets (`custom-references`, `payment-proofs`, `return-evidence`, `pattern-deliverables`) **disable direct client `anon` and `authenticated` `SELECT` / `INSERT` / `UPDATE` / `DELETE` Storage RLS access** (retaining `service_role` access + `public.is_admin()` management). Every private upload and download flows exclusively through `POST /api/uploads/sign` (`import "server-only"`), which verifies authentication or HMAC-signed guest cookie + DB `order_access_tokens`, target record ownership, MIME allowlist, and file size before issuing 5–15 minute signed URLs—preventing object-path guessing and guest/auth mismatch bugs.

| Bucket | Visibility | Canonical Object Path Convention | Read (`SELECT`) | Write / Delete |
| :--- | :--- | :--- | :--- | :--- |
| **`product-media`** | **Public** | `products/<product_id>/<uuid>.<ext>` | Public read (`bucket_id = 'product-media'`) | `is_admin()` only |
| **`custom-references`** | **Private** | `custom-requests/<customer_id>/<custom_request_id>/<uuid>.<ext>` | Server-issued short-TTL signed URL for request owner or `is_admin()` | Server-issued signed upload URL for owner (`jpeg/png/webp`, max 5 MB) or `is_admin()` |
| **`payment-proofs`** | **Private** | `orders/<order_id>/payments/<uuid>.<ext>` or `custom-requests/<custom_request_id>/payments/<uuid>.<ext>` | Server-issued short-TTL signed URL for verified order/request owner, guest session, or `is_admin()` | Server-issued signed upload URL (`jpeg/png/webp/pdf`, max 5 MB) for owner/guest session or `is_admin()` |
| **`return-evidence`** | **Private** | `orders/<order_id>/returns/<uuid>.<ext>` | Server-issued short-TTL signed URL for order owner/guest session or `is_admin()` | Server-issued signed upload URL (`jpeg/png/webp`, max 5 MB) for order owner/guest session; `DELETE` `is_admin()` only |
| **`pattern-deliverables`** | **Private** | `custom-requests/<customer_id>/<custom_request_id>/deliverables/<uuid>.<ext>` | Server-issued short-TTL signed URL for owner (after 100% payment verification & delivery) or `is_admin()` | `is_admin()` only |

### 7.4 Centralized Environment Variable Inventory (`.env.example`)

Never invent real secrets or place private keys in `NEXT_PUBLIC_*`.

| Variable Name | Exposure | Required | Purpose | Security & Rotation Notes |
| :--- | :--- | :--- | :--- | :--- |
| `NEXT_PUBLIC_SUPABASE_URL` | **Public** (Browser + Server) | Yes | Independently owned Supabase project URL | Public endpoint identifier; RLS enforces data isolation |
| `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` | **Public** (Browser + Server) | Yes | Supabase public publishable key (`sb_publishable_*`) for SSR/client auth | Subject to strict PostgreSQL RLS |
| `NEXT_PUBLIC_WHATSAPP_BUSINESS_NUMBER` | **Public** (Browser + Server) | Yes | Digits-only E.164 WhatsApp Business number | Used by `wa.me` deep-link builder |
| `NEXT_PUBLIC_APP_URL` | **Public** (Browser + Server) | Yes | Canonical HTTPS Vercel URL | Used for Auth PKCE callbacks and portal links |
| `SUPABASE_SECRET_KEY` | **Server-Only** (`import "server-only"`) | Yes | Privileged Supabase server secret key (`sb_secret_*`) resolving to `service_role` | Never expose to client/Git/logs; rotate immediately if leaked |
| `CRON_SECRET` | **Server-Only** | Yes (Vercel) | Bearer token authorizing `/api/internal/cron/release-reservations` | High-entropy CSPRNG string; rotate periodically in Vercel |
| `GUEST_SESSION_SECRET` | **Server-Only** | Yes | 256-bit HMAC-SHA256 key signing `HttpOnly` guest cookies | Rotate periodically (invalidates active cookies safely; DB tokens remain valid) |
| `WHATSAPP_CLOUD_API_TOKEN` *(Future)* | **Server-Only** | Optional / Deferred | Planned automated WhatsApp OTP & notifications | Unselected provider dependency; omit until vendor chosen |
| `EMAIL_PROVIDER_API_KEY` *(Future)* | **Server-Only** | Optional / Deferred | Planned transactional email alerts & guest access emails | Unselected provider dependency; omit until vendor chosen |

---

## 8. Business Workflows, WhatsApp Coordination & Payment/Agreement Management

### 8.1 WhatsApp-First Integration Rules (`src/lib/domain/whatsapp.ts`)
1. **Persist First, Link Second**: Every `wa.me` link references a persisted `TE-ORD-YYYYMMDD-XXXX` or `TE-CUS-YYYYMMDD-XXXX`.
2. **Strict Privacy Filter**: `wa.me` query text may include **only** the reference ID and non-sensitive product titles/sizes/listed NGN prices (or service type & garment type). It **must never** include body measurements, delivery addresses, payment proofs, or permanent security tokens.
3. **Non-Authoritative Signal**: Clicking WhatsApp logs `whatsapp_link_opened` in `communication_logs` and never implies message delivery, agreement, or payment.

### 8.2 Thrift Order, Negotiation, Reservation, Payment Timing & Delivery Lifecycle
1. **Pre-Order Policy, Notification Choice & Hold Creation**: Storefront displays the general no-refund, 24h exchange, and misdescribed-item policies (`returns_policy_acknowledged_at`). Customer provides valid contact details and actively selects `notification_preference` (**no default**: valid WhatsApp for `whatsapp_only`/`both`; valid email for `email_only`/`both`) plus `delivery` vs. `pickup`. Submitting (`POST /api/orders`) locks each `products` row (`FOR UPDATE`), excludes/clears expired holds (`expires_at <= now()`), checks `requested_quantity <= (stock_quantity - SUM(active unexpired held))`, and inserts a **strict, non-extendable 24-hour reservation** (`pending_whatsapp`) without decrementing physical `stock_quantity`, displaying the immediate portal access link (+ emailing if address supplied & provider enabled).
2. **WhatsApp Negotiation & Versioned Agreement**: Owner and customer negotiate final price, delivery vs. pickup, WhatsApp-quoted delivery fee, and expected date. While the hold is active, admin records `agreement_versions` (`v1`, or `v2+` on revision) including `delivery_fee_minor` in `total_agreed_minor` (`agreement_pending`).
3. **Customer Confirmation**: Customer opens secure portal link (`/agreements/review/[token]` exchanging into `HttpOnly` HMAC cookie, or `/account`), reviews terms, and confirms (`agreement_confirmed`, populating `orders.agreed_total_minor`).
4. **Mandatory 100% Upfront Payment Within 24h (Delivery & Pickup)**:
   - Every thrift order (both delivery and studio pickup) requires **100% of the agreed total** received and manually verified by an authorized admin **within the 24-hour reservation window**.
   - **Pay-on-pickup, pay-on-delivery, and partial-payment exceptions are NOT permitted.**
   - **Courier dispatch and studio pickup handover are strictly prohibited until payment is verified.**
5. **Bank Details Visibility & Payment Receipts (Option A)**:
   - Bank transfer details are displayed inside the website **only after** `agreement_confirmed` (never before terms are confirmed, and hidden if expired). **Never hardcode real bank credentials in source code or docs.**
   - Customers upload receipts via `/orders/[orderNumber]` into private `payment-proofs`; admins may also record payment evidence received via WhatsApp (`recorded_by_admin_id`). Claims/receipts never auto-mark orders paid or pause the 24h timer.
6. **Automatic 24h Expiry**: If 100% payment is not received and manually verified before `expires_at <= now()`, `release_expired_reservations()` (via Vercel Cron + inline DB checks) marks the hold, order, and pending agreements `'expired'`, restores product availability (without touching `stock_quantity` since holds never decremented it), logs `reservation_expired`, and blocks dispatch/pickup/late confirmations.
7. **Verified Fulfilment & Delivery**: Once an authorized admin calls `verify_payment()` within the 24h window → `inventory_reservations` becomes `'converted'`, physical `products.stock_quantity` decrements atomically by `quantity` (transitioning to `'sold'` when `0`), and fulfilment (`deliveries`) permits dispatch/pickup handover and stamps `delivered_at` (`'delivered'`) or `collected_at` (`'collected'`).

### 8.3 Custom Fashion Lifecycle & 100% Payment Gate (Separate Policy)
1. **Registered Intake**: Customer submits `custom_dressmaking` or `pattern_drafting` (with `digital_pattern`, `physical_pattern`, or `digital_and_physical_pattern`), body measurements in **inches (`in`)**, active `notification_preference` (**no default**; server-validated & DB-validated via `create_custom_request(...)` against `profiles.whatsapp_number` / `profiles.email`), and private `custom-references` (`submitted`).
2. **Case-by-Case WhatsApp Terms & Payment Schedule**: Owner and customer negotiate scope, pricing, delivery fee, and payment schedule (`full_upfront`, `deposit_and_balance`, or `instalments`) on WhatsApp. Admin records `agreement_versions` + `payment_schedule_items`; customer confirms on website (`agreement_confirmed`), unlocking website bank transfer details.
3. **Manual Verification & 100% Production Gate**: Customer submits NGN payment claims/proofs (`claimed` / `proof_submitted` — never auto-paid). Authorized admin verifies each payment (`amount_verified_minor`, `outstanding_balance_minor`, `unpaid` | `partially_verified` | `fully_verified`). **`in_production` remains strictly blocked at UI, API, and DB `CHECK` layers until 100% of `agreed_total_minor` is verified (`outstanding_balance_minor = 0`)**.
4. **Revisions/Amendments & Deliverables**: Scope/price/schedule changes append a new `agreement_versions` row (`v2+`) requiring fresh customer confirmation (transitioning back to `payment_pending` if an amendment increases the balance) and 100% verification before production/delivery continues. Digital patterns are delivered privately via `pattern-deliverables`; physical garments/patterns track dispatch/pickup in `deliveries`.

### 8.4 General Thrift Returns/Exchanges, Misdescribed Items & Returned Garment Lifecycle
- **Policy A — General Returns, Exchanges & Refunds (Intact Baseline)**:
  - Strict **no-refund** default; change of mind or dissatisfaction creates zero refund entitlement. Refunds occur only via voluntary owner exception.
  - Item-level exchanges require `order_item_id`, submission within **24 hours** of `delivered_at` / `collected_at`, and clear defect photographs (`return-evidence`), remain discretionary based on replacement availability and returned item condition, and are settled manually outside the website.
- **Policy B — Separate Policy: Items Significantly Different from Advertised Description**:
  - Classified separately (`claim_category = 'significantly_different_from_description'`, `request_type = 'misdescribed_item'`) from `change_of_mind` / `general_exchange`, requiring `order_item_id` (composite-FK verified against `orders`).
  - Customer must report within **24 hours** of delivery/collection with mandatory clear photographic evidence (`evidence_count >= 1`).
  - Owner reviews the **original product listing reference and purchase-time snapshot** (`original_product_id`, `original_listing_snapshot`) alongside complaint details and submitted photos, and manually determines the appropriate resolution—which may include an **owner-approved exchange** (`approved_misdescribed_exchange`) or an **owner-approved refund** (`approved_misdescribed_refund`), or `declined`.
  - **Zero Automatic Approvals/Refunds**: Both policies forbid automated approvals or in-app payouts, record full timestamps/reasons/amounts/admin IDs, and flag statutory consumer-protection compliance requirements for formal legal review without inventing legal exceptions.
- **Returned One-of-One Thrift Item Lifecycle**:
  - A returned one-of-one garment is **never automatically reactivated** (`status = 'active'`) upon return approval or external completion.
  - After physically receiving and inspecting the item, an authorized admin manually records an audited product decision in `/admin/products` + `admin_audit_logs`: **Re-list** (transition to `'draft'` for updated photos/condition review before re-publishing `'active'`), **Keep unavailable** (retain non-catalog state), or **Archive** (`'archived'`).

### 8.5 Customer Notification Preferences & Provider Integration Boundary
- **Mandatory Active Selection**: Customers must actively select `whatsapp_only`, `email_only`, or `both` with **NO pre-selected default**; they may change it later via `/account` or verified `/orders/[orderNumber]`. Selecting `email_only` or `both` requires an email address on record.
- **Business-Rule Independence**: Notification preferences and delivery failures **never** alter order validity, 24-hour reservation expiry, payment verification, or return deadlines; authoritative order/agreement/payment state always remains accessible in the website portal.
- **Manual vs. Automated Integration Boundary**:
  - **Existing Manual Channel**: Deterministic `wa.me` deep links for human owner/customer chat + `communication_logs`.
  - **Planned Automated Notifications (Dependencies Unselected)**: Automated outbound WhatsApp Cloud API messages (including lost-link recovery OTPs) and transactional emails require selecting and integrating external providers in Phase 2/4. No vendor is assumed or hardcoded. All future dispatch attempts write to `notification_logs` (`queued`, `sent_to_provider`, `failed`, `skipped_no_provider`) and **never** assert recipient delivery solely because a send was attempted.

---

## 9. Migration Strategy & Engineering Governance

### 9.1 Supabase Migration Conventions
1. **Supabase CLI Only**: Sequential `supabase/migrations/YYYYMMDDHHMMSS_<description>.sql` files; zero manual unrecorded Dashboard schema drift.
2. **Coupled Security**: Every `CREATE TABLE` enables RLS and declares policies in the same migration.
3. **Migration Ordering**: (1) Helpers & `profiles` + escalation trigger + `is_admin()`, (2) Catalog & measurements, (3) Orders, `order_items`, reservations, `order_access_tokens` & `order_recovery_challenges`, (4) Custom requests, (5) `agreements`, `agreement_versions` & deferred circular FK + schedule items, (6) `payments`, `deliveries`, returns/evidence, `communication_logs`, `notification_logs` & `admin_audit_logs`, (7) Storage buckets & signed-URL-only private bucket rules, (8) Atomic RPCs + protected `bootstrap_initial_admin`.
4. **Type Sync & Rollback**: Regenerate `src/types/database.ts` via `supabase gen types typescript` after every migration. Production uses forward-compensating rollbacks (`YYYYMMDDHHMMSS_revert_*.sql`) and documented PR rollback plans.

### 9.2 AI Coding & GitHub Pre-Merge Governance
- **Strict TypeScript & Purity**: `strict: true`, `noUncheckedIndexedAccess: true`, NGN integer kobo (`*_minor`), inches-only measurements (`in`), Tailwind CSS only.
- **No Fabricated Data or Mock Flows**: Zero fake catalog items, fake bank credentials, fake WhatsApp "sent" states, or `setTimeout` payment/return stubs.
- **GitHub Pre-Merge Verification (`Samstic/tianah-empire-storefront`)**: No direct unverified pushes to `main`. Every PR requires diff verification (no secrets, no container artifacts), `npx tsc --noEmit`, `npm run lint`, `npm run build`, and verified migration/RLS parity.

---

## 10. Testing and Verification Requirements *(Implementation Acceptance Tests — Not Yet Executed)*

Before any implementation phase merges into `main`:
1. **Static Checks**: `npx tsc --noEmit`, `npm run lint`, and `npm run build` pass with zero errors.
2. **Domain Unit Tests**: State-machine transitions (including thrift 100% 24h payment gate banning pay-on-pickup/delivery/partials), NGN kobo math, agreement version immutability, active notification-preference validation across both `orders` and `custom_requests` (no default; valid WhatsApp/email enforcement), and `wa.me` sanitization (zero PII/tokens).
3. **Security, Bootstrap & Access-Control Tests**:
   - Cross-role RLS tests (`anon`, `customer`, `admin`): verify customers cannot self-promote `profiles.role` or verify `payments`.
   - Initial admin bootstrap tests: verify `anon` and `authenticated` callers (including `seyontovisode2@gmail.com` from a browser client) receive permission denied on `bootstrap_initial_admin()`, verify unconfirmed email and repeat invocations fail cleanly, verify `service_role` promotes only `seyontovisode2@gmail.com` when zero admins exist, and verify `admin.bootstrapped` writes to `admin_audit_logs`.
   - Notification contact tests: verify `custom_requests` and `orders` reject missing/invalid email when selecting `email_only`/`both`, reject missing/invalid WhatsApp number when selecting `whatsapp_only`/`both`, and block `profiles` updates that clear required contact fields while open requests rely on them.
   - Guest session & recovery tests: verify HMAC-SHA256 `HttpOnly` cookie checks DB `revoked_at`/`expires_at`, OTP recovery enforces single-use `consumed_at` + 5-attempt cap, and no private order data leaks prior to WhatsApp ownership verification.
4. **Concurrency & Inventory Allocation Acceptance Scenarios**:
   - **Scenario A**: Two simultaneous requests for 3 units when `stock_quantity = 5` → one succeeds (`remaining_stock` drops to 2), the second fails with insufficient remaining stock (`409 Conflict`).
   - **Scenario B**: Two simultaneous requests for the final available unit (either one-of-one `stock_quantity = 1` or multi-stock `remaining_stock = 1`) → one succeeds, the second fails (`409 Conflict`).
   - **Scenario C**: A reservation expiring (`expires_at <= now()`) while another customer attempts to reserve the released quantity → expired hold is excluded/released atomically without double-counting `stock_quantity`, and the new customer succeeds.
   - **Scenario D**: Customer attempting to reserve more units than `remaining_stock` (e.g., requesting 4 when 5 on hand and 2 held) → rejected cleanly with zero stock modification.
   - **Scenario E**: Multiple concurrent reservations that collectively equal, but do not exceed, available stock (e.g., 2 + 2 + 1 when `stock_quantity = 5`) → all succeed sequentially under `FOR UPDATE`, while any additional request sees `remaining_stock = 0` and fails; verified payments decrement `stock_quantity` cleanly without double-counting.
5. **Expiry, Custom Gate & Return/Complaint Tests**:
   - Verify `release_expired_reservations()` expires unpaid/unverified holds across all stages at 24h without extension (even if a payment claim was submitted), restores availability, and blocks dispatch/pickup/late claims.
   - Verify partial deposits set `partially_verified` while keeping `in_production` blocked until 100% (`fully_verified`, balance `0`).
   - Verify `exchange` and `misdescribed_item` require valid same-order `order_item_id` + >=1 photo, compute 24h deadline from `delivered_at` / `collected_at`, preserve `original_listing_snapshot`, reject non-admin decisions, never auto-reactivate returned thrift stock, and isolate private Storage signed URLs.

---

## 11. Remaining Unresolved Decisions & Technical Dependencies

### 11.1 Remaining Owner / Legal Decisions
1. **Legal Compliance Review**: Conduct formal legal review of the Thrift No-Refund Default, 24-Hour Discretionary Exchange, and 24-Hour Misdescribed-Item Policies against applicable consumer-protection and e-commerce regulations prior to production launch (do not invent statutory exceptions).

### 11.2 Outstanding Technical Implementation Dependencies (No Vendor Selected Yet)
1. **Transactional Email Provider Selection**: Required before Phase 4 if automated guest checkout emails, lost-link emails, and `email_only` / `both` notification preferences dispatch real emails (e.g., Resend / Postmark / Supabase custom SMTP).
2. **WhatsApp Cloud API / OTP Provider Selection**: Required before Phase 4 automated WhatsApp notifications and `/orders/recover` one-time WhatsApp verification code delivery can go live (must be chosen without assuming an existing OTP provider).
3. **Merchant Bank Account Configuration Store**: Define how verified TIANAH EMPIRE bank transfer details are entered by the owner (protected server env or admin settings record) so they display post-agreement confirmation without ever hardcoding credentials in source code.

---

## 12. Corrected Phased Roadmap

| Phase | Scope & Deliverables | Gate / Status |
| :--- | :--- | :--- |
| **Phase 0** *(Completed)* | Initial project direction, core business/WhatsApp-first policy capture, and workspace preparation (`README.md`, minimal container `server.mjs`). | **Complete** |
| **Phase 1** *(Current)* | Architecture reconciliation (`TIANAH_EMPIRE_ARCHITECTURE.md`), `docs/*.md` alignment, technical audit, and owner review/formal approval. | **In Progress — Awaiting Formal Owner Approval** |
| **Phase 2** *(Next Implementation Phase)* | **Foundation & Supabase Setup**: Install Next.js, TypeScript, Tailwind, Zod, and Supabase packages (retiring `server.mjs`); configure `.env.example` & Vercel Cron; author Supabase SQL migrations (tables, composite FKs, triggers, RLS, 5 Storage buckets, atomic RPCs, protected `seyontovisode2@gmail.com` bootstrap); generate `src/types/database.ts`. | **Blocked until Phase 1 Formally Approved** |
| **Phase 3** | **Core Domain, Auth & Public Storefront**: Implement `src/lib/domain/*`, Zod validators, safe `wa.me` builder, Supabase Auth, public thrift catalog, policy disclosures, explicit notification preference intake, and guest/registered thrift order request + 24h hold flow. | Blocked until Phase 2 |
| **Phase 4** | **Customer Portals (Agreements, Recovery, Payments, Custom & Returns)**: Implement `/orders/[orderNumber]` (HMAC `HttpOnly` guest session), `/orders/recover` (OTP flow), `/agreements/review/[token]`, post-confirmation bank details & `payment-proofs` uploads, `/custom-orders` (inches + private references + digital/physical deliverables), and item-level 24h exchange / misdescribed-item intake. | Blocked until Phase 3 |
| **Phase 5** | **Private Administration Dashboard**: Implement role-gated `/admin/*` operations (negotiation queue, versioned agreements & payment schedules, manual payment verification + WhatsApp evidence attachment, 100% custom production gate, deliveries, side-by-side misdescribed-item review, manual post-return product inspection, notification/audit logs) + Vercel Cron expiry endpoint. | Blocked until Phase 4 |
| **Phase 6** | **Verification, Hardening & Launch**: Run static checks, unit tests, cross-role RLS & one-of-one concurrency tests, OTP/email provider integration tests, legal policy copy review, and GitHub PR verification before merging to `main` and deploying to Vercel + Supabase. | Blocked until Phase 5 |
