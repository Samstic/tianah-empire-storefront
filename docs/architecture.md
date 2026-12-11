# TIANAH EMPIRE — Application Architecture (WhatsApp-First Business Model)

> **Document Status**: Phase 1 Reconciled Architecture (Awaiting Formal Owner Approval).  
> **Master Specification**: Synchronized with `TIANAH_EMPIRE_ARCHITECTURE.md` (Single Source of Truth).  
> **Existing Workspace State**: Only `README.md`, `TIANAH_EMPIRE_ARCHITECTURE.md`, `TIANAH_EMPIRE_PHASE_1_REVIEW.md`, `docs/*.md`, minimal `package.json`, and zero-dependency `server.mjs` placeholder (`0.0.0.0:3000`) exist. Next.js, TypeScript, Tailwind CSS, and Supabase code have **not** been implemented yet (Phase 2 is blocked until Phase 1 approval).

---

## 1. Core Business Principle

TIANAH EMPIRE operates on a **human-assisted, WhatsApp-first commerce model** across **Curated Thrift Clothing**, **Custom Dressmaking**, and **Pattern Drafting Services** in **NGN** (`₦`, stored as integer minor units / kobo):
- **The Website** is the authoritative **storefront**, **customer portal**, and **business record system** (catalog, 24-hour thrift reservations, guest access recovery, custom measurement intake in inches, immutable agreement versions, post-confirmation bank details, manual payment verification, fulfilment tracking, and post-delivery return/complaint records).
- **WhatsApp Business** is the primary **human communication, negotiation, and informal agreement channel** where the owner and customer discuss final pricing, fabric/materials, amendments, delivery fees, delivery/collection method, and expected dates.
- **No Rigid Automated Checkout**: Transactions must not be forced into impersonal automated e-commerce flows. However, **WhatsApp activity is never assumed to be a binding system state**—only terms explicitly recorded by an administrator and confirmed by the customer on the website constitute a binding agreement, and only manually verified payments count as paid.
- **Thrift vs. Custom Payment Separation**:
  - **Thrift Orders**: Require **100% of the agreed total** (including agreed delivery fee) received and manually verified by an admin **within the 24-hour reservation window** for **both courier delivery and studio pickup**. Pay-on-pickup, pay-on-delivery, and partial-payment exceptions are prohibited.
  - **Custom Fashion**: Supports case-by-case WhatsApp payment arrangements (deposits, instalments, or full upfront), with **100% of the agreed total verified before production (`in_production`) begins**.

---

## 2. System Surfaces & Stack

| Layer | Technology | Ownership & Responsibility |
| :--- | :--- | :--- |
| **Web Runtime** | Next.js (App Router) + TypeScript (`strict: true`) *(Confirmed)* | Storefront, customer portal, admin dashboard, and authoritative server APIs (retires `server.mjs` in Phase 2) |
| **Production Hosting** | Vercel *(Confirmed)* | Hosts Next.js SSR/API routes and scheduled Vercel Cron triggers (`CRON_SECRET`-authenticated) |
| **Styling** | Tailwind CSS (`@import "tailwindcss";`) *(Confirmed)* | Editorial luxury-thrift & atelier UI tokens in `src/app/globals.css` |
| **Validation** | Zod *(Proposed)* | Strict runtime validation on client forms and all server Route Handlers |
| **Backend & Database** | Independently owned **Supabase** (PostgreSQL, Auth, Storage, RLS) *(Confirmed)* | Sole system of record; zero secondary backends, Firebase, or Cloud SQL substitutions |
| **Negotiation Channel** | WhatsApp Business (`wa.me` deep links) *(Confirmed)* | Human conversation link carrying non-sensitive reference IDs only |
| **Automated Providers** | Unselected *(Deferred Dependencies)* | Email provider & WhatsApp Cloud API/OTP provider remain unselected until Phase 2/4 owner selection |

---

## 3. Proposed Folder Structure

```text
tianah-empire-storefront/
├── TIANAH_EMPIRE_ARCHITECTURE.md          # Phase 1 reconciled master architecture spec
├── docs/
│   ├── architecture.md
│   ├── database-schema.md
│   ├── security-and-rls.md
│   ├── workflows-and-migrations.md
│   └── ai-coding-rules.md
├── supabase/
│   ├── config.toml
│   ├── migrations/                        # Append-only timestamped SQL migrations (RLS coupled)
│   └── seed.sql                           # Structural categories only (no fake products or plaintext secrets)
├── public/
│   └── brand/                             # Static brand logos/wordmarks only (never fake product photos)
├── src/
│   ├── app/
│   │   ├── (storefront)/                  # Public storefront & guest-capable thrift orders
│   │   │   ├── layout.tsx
│   │   │   ├── page.tsx
│   │   │   ├── shop/
│   │   │   │   ├── page.tsx               # Curated thrift & ready-to-wear catalog
│   │   │   │   └── [slug]/page.tsx        # Condition grade, garment measurements (in), policy disclosure
│   │   │   ├── request-order/
│   │   │   │   └── page.tsx               # Guest-capable thrift order request & 24h hold creation
│   │   │   ├── orders/
│   │   │   │   ├── recover/page.tsx       # Guest lost-link recovery (order_number + WhatsApp OTP)
│   │   │   │   └── [orderNumber]/page.tsx # Customer/guest portal (status, post-confirm bank details, payment proof, 24h returns)
│   │   │   ├── custom-orders/
│   │   │   │   └── page.tsx               # Auth-required dressmaking & pattern drafting intake (inches)
│   │   │   ├── agreements/
│   │   │   │   └── review/[token]/page.tsx # Secure token -> HttpOnly session review & confirmation
│   │   │   ├── policies/
│   │   │   │   └── returns/page.tsx       # Public thrift no-refund, 24h exchange & misdescribed-item policies
│   │   │   └── account/
│   │   │       └── page.tsx               # Registered customer portal (orders, custom requests, measurements, notification pref)
│   │   ├── (admin)/                       # Private TIANAH EMPIRE Admin Dashboard
│   │   │   └── admin/
│   │   │       ├── layout.tsx             # Server-verified admin role gate (getUser + profiles.role === 'admin')
│   │   │       ├── page.tsx               # Operations overview & expiring 24h hold alerts
│   │   │       ├── negotiations/          # WhatsApp negotiation queue (orders & custom requests)
│   │   │       ├── agreements/            # Pending confirmations, quote creation & immutable revisions
│   │   │       ├── payments/              # Manual NGN payment verification + WhatsApp evidence attachment
│   │   │       ├── orders/                # Thrift order lifecycle & reservation control
│   │   │       ├── returns/               # Returns, exchanges & misdescribed-item review (vs. original listing)
│   │   │       ├── custom-requests/       # Dressmaking & pattern drafting queue + deliverable management
│   │   │       ├── deliveries/            # Courier/pickup dispatch & digital pattern delivery tracking
│   │   │       ├── products/              # Inventory CRUD, media & manual post-return garment inspection
│   │   │       └── settings/              # Audit/notification logs & verified admin role grants
│   │   ├── auth/
│   │   │   ├── login/page.tsx
│   │   │   ├── register/page.tsx
│   │   │   └── callback/route.ts
│   │   ├── api/
│   │   │   ├── health/route.ts
│   │   │   ├── cart/validate/route.ts     # Live catalog price & availability check
│   │   │   ├── orders/route.ts            # Guest/auth thrift order request + 24h reservation RPC
│   │   │   ├── orders/access/route.ts     # Exchanges raw guest token for HMAC-signed HttpOnly cookie
│   │   │   ├── orders/recover/route.ts    # Guest lost-link challenge creation & single-use OTP verification
│   │   │   ├── notifications/preference/route.ts # Explicit customer/order notification preference updates
│   │   │   ├── returns/route.ts           # Submit item-level exchange or misdescribed-item complaint (24h check + photos)
│   │   │   ├── custom-requests/route.ts   # Auth-required custom fashion intake
│   │   │   ├── agreements/[id]/confirm/route.ts # Customer agreement acceptance/decline
│   │   │   ├── payments/claim/route.ts    # Customer payment claim / transfer receipt submission
│   │   │   ├── uploads/sign/route.ts      # Server-validated short-TTL signed URLs for all 4 private Storage buckets
│   │   │   ├── internal/cron/release-reservations/route.ts # CRON_SECRET-gated 24h expiry sweep
│   │   │   └── admin/...                  # Admin-gated quote revision, payment verification, return/complaint decisions, delivery & product inspection updates
│   │   ├── layout.tsx
│   │   └── globals.css
│   ├── components/
│   │   ├── ui/
│   │   ├── shared/
│   │   ├── storefront/                    # CartDrawer, WhatsAppOrderCard, AgreementReviewCard, InchesMeasurementForm, NotificationPreferenceField, ReturnsPolicyBanner, ExchangeEvidenceUploader
│   │   └── admin/                         # NegotiationQueue, AgreementVersionComposer, PaymentVerifier, ReturnDecisionPanel, PostReturnInspectionPanel, CommTimeline
│   ├── lib/
│   │   ├── supabase/
│   │   │   ├── client.ts                  # Browser client (publishable key only)
│   │   │   ├── server.ts                  # SSR cookie client (@supabase/ssr)
│   │   │   ├── middleware.ts
│   │   │   └── admin.ts                   # `import "server-only"` elevated secret-key client
│   │   ├── domain/                        # Pure TS state machines, NGN math, WhatsApp safe builder
│   │   │   ├── inventory.ts
│   │   │   ├── orders.ts
│   │   │   ├── returns.ts
│   │   │   ├── custom-requests.ts
│   │   │   ├── agreements.ts
│   │   │   ├── payments.ts
│   │   │   ├── deliveries.ts
│   │   │   └── whatsapp.ts
│   │   ├── validators/                    # Zod schemas (NGN integer kobo, inches measurements, notification preferences)
│   │   └── utils/
│   │       ├── currency.ts                # NGN minor-unit (kobo) formatting
│   │       ├── tokens.ts                  # CSPRNG token gen, SHA-256 hashing, HMAC-SHA256 guest cookie signing
│   │       └── references.ts
│   ├── hooks/
│   └── types/
│       ├── database.ts                    # Generated via Supabase CLI
│       └── domain.ts
├── .env.example
├── vercel.json                            # Cron schedule for reservation expiry sweep
├── next.config.ts
├── tsconfig.json
└── package.json
```

---

## 4. Module Boundaries & Responsibilities

### 4.1 Storefront & Customer Portal (`(storefront)`)
- **Guest Thrift Ordering & Access Recovery**:
  - Browsing `/shop` and submitting a thrift order request (`/request-order`) require **no registration**.
  - Guests submit contact name, WhatsApp number (valid E.164 when required by preference), optional email (valid format; required if selecting `email_only` or `both`), **mandatory active `notification_preference` with NO default selection**, fulfilment preference (`delivery` | `pickup`), and mandatory policy acknowledgment (`returns_policy_acknowledged_at`), validated identically via Zod and DB `CHECK` constraints.
  - Submission runs `create_order_with_reservation` (acquiring `SELECT ... FOR UPDATE` on `products`, checking `requested_quantity <= remaining_stock`, and creating a **24-hour** hold without decrementing physical `stock_quantity`), creates `order_access_tokens` (`scope = 'order_portal'`), sets an HMAC-SHA256 signed `HttpOnly` session cookie, displays the immediate secure access link on screen (+ sends an email copy if provided & provider configured), and returns a safe `wa.me` link.
  - Guests who lose their immediate link recover access at `/orders/recover` (`POST /api/orders/recover`) by matching `order_number` + one-time verification of their registered WhatsApp number (`order_recovery_challenges`), without exposing any private order data prior to OTP verification.
- **Pre-Order Policy Visibility & Item-Level 24h Returns**:
  - The **Thrift No-Refund Default, 24-Hour Discretionary-Exchange & Separate Misdescribed-Item Policies** are displayed clearly on `/shop/[slug]`, Cart Drawer, `/request-order`, and `/policies/returns`.
  - Exchange requests (`general_exchange`) and misdescribed-item complaints (`significantly_different_from_description`) are submitted at the **item level** (`order_item_id NOT NULL`) through `/orders/[orderNumber]` within 24 hours of delivery/collection (`delivered_at` / `collected_at`), requiring clear photographs uploaded via server-signed URLs (`return-evidence`).
- **Post-Confirmation Bank Details & Receipts**:
  - `/orders/[orderNumber]` and `/custom-orders` display bank transfer details **only after** `agreement_confirmed` (and hide them if a thrift hold expires). Bank details are never hardcoded in source code or docs.
  - Customers submit payment claims and upload transfer receipts via `/api/uploads/sign` into the private `payment-proofs` bucket.
- **Registered Custom Fashion Portal**:
  - `/custom-orders` and `/account` require Supabase Auth registration/login. Customers submit body measurements strictly in **inches (`in`)**, active `notification_preference` (**no default**; server-validated and DB-validated atomically against `profiles.whatsapp_number` / `profiles.email` via `create_custom_request(...)`), private inspiration images (`custom-references`), service type (`custom_dressmaking` | `pattern_drafting`), and pattern deliverable preference (`digital_pattern` | `physical_pattern` | `digital_and_physical_pattern`), and view agreed total price, payment schedule, deadlines, verified payments received, and outstanding balance.
- **Secure Agreement Confirmation Portal**:
  - `/agreements/review/[token]` exchanges raw tokens into an `HttpOnly`, `Secure`, `SameSite=Lax` HMAC session cookie via `/api/orders/access` and displays the immutable recorded `agreement_versions` breakdown for explicit customer **Confirm** or **Decline**.

### 4.2 Private Administration Dashboard (`(admin)`)
Server-gated by `supabase.auth.getUser()` + `profiles.role === 'admin'` and protected by PostgreSQL RLS across all operational views:
1. **WhatsApp Negotiation Queue (`/admin/negotiations`)**: Active thrift orders (`pending_whatsapp`, `negotiating`) with live non-extendable 24-hour reservation countdowns (plus expired-hold warnings) and custom requests (`submitted`, `negotiating`).
2. **Pending Customer Agreements & Quote Versioning (`/admin/agreements`)**: Append-only `agreement_versions` (`1, 2, 3...`, `original` | `revised` | `amendment`) and `payment_schedule_items`, never overwriting prior versions.
3. **Manual Payment Verification & WhatsApp Evidence (`/admin/payments`)**: Inspect customer receipts via signed URLs; upload and attach payment evidence received via WhatsApp (`recorded_by_admin_id`) into `payment-proofs`; manually verify settled NGN amounts (enforcing 100% within 24h for thrift orders, and tracking deposit/instalment milestones + 100% gate for custom fashion).
4. **Orders, Inventory & Manual Post-Return Garment Inspection (`/admin/orders`, `/admin/products`)**: Enforces fulfilment prerequisites (blocks dispatch & studio pickup handover until 100% payment verified; rejects expired holds). For returned one-of-one thrift garments, admins physically inspect the item and manually record a decision (`Re-list` via `'draft'`, `Keep unavailable`, or `'archived'`) logged to `admin_audit_logs`—never auto-reactivating returned stock.
5. **Custom Requests & Deliverables (`/admin/custom-requests`)**: Inspect inches measurements, private reference photos, pattern deliverable format, payment balance status, and production milestones (`in_production` strictly blocked until 100% of agreed amount is verified).
6. **Deliveries (`/admin/deliveries`)**: Manage courier dispatch, studio pickup readiness, exact `delivered_at` / `collected_at` timestamps (`'delivered'` / `'collected'`), or private `pattern-deliverables` releases—all strictly gated on verified payment.
7. **Returns, Exchanges & Misdescribed-Item Complaints (`/admin/returns`)**: Separately categorizes `change_of_mind`/`general_exchange` from `significantly_different_from_description` complaints; displays the **original product listing reference and purchase-time listing snapshot** side-by-side with uploaded photos (via short-TTL signed URLs), 24-hour timing flags, owner decisions, reasons, approved NGN amounts, returned-item inspection notes, timestamps, and responsible administrators.
8. **Admin Governance, Notification & Audit Logs (`/admin/settings`)**: Inspect `admin_audit_logs`, review `notification_logs` dispatch attempts, and grant/revoke staff admin roles (existing verified admins only).

---

## 5. Data Flows & WhatsApp Integration Architecture

### 5.1 Safe WhatsApp Deep-Link Rules
`src/lib/domain/whatsapp.ts` constructs `https://wa.me/<E164_BUSINESS_NUMBER>?text=<encoded_summary>` under strict privacy constraints:
- **Allowed in `wa.me` URL**: Canonical Reference (`TE-ORD-*` or `TE-CUS-*`) and non-sensitive summary (product titles/sizes/listed NGN prices, or service type & garment category).
- **Strictly Prohibited in `wa.me` URLs**: Private customer body measurements, residential/delivery street addresses, payment proofs, or permanent access tokens/raw review URLs.
- **Non-Authoritative Semantics**: Clicking "Chat on WhatsApp" logs `whatsapp_link_opened` in `communication_logs`; it never proves delivery, creates an agreement, or confirms payment.

### 5.2 High-Level Transaction Flows
1. **Thrift Order Flow**:
   - Customer reviews pre-order policy, supplies valid contact fields, actively selects `notification_preference` (no default; matching `whatsapp_only` / `email_only` / `both` contact validation) and `delivery` vs. `pickup` → `POST /api/orders` runs `create_order_with_reservation` (acquiring `SELECT ... FOR UPDATE` on `products`, verifying `requested_quantity <= remaining_stock`, and creating a strict non-extendable 24-hour hold without decrementing physical `stock_quantity`) → sets HMAC `HttpOnly` portal cookie + shows immediate link (+ email copy if provided & enabled) + returns safe `wa.me` link.
   - Customer & owner negotiate on WhatsApp → Admin records `agreement_versions` (`v1`, including `delivery_fee_minor` if applicable) while reservation is active → Customer confirms on website (`agreement_confirmed`) → Website displays bank transfer details.
   - Customer pays 100% via bank transfer / studio prepayment and uploads receipt (or admin attaches WhatsApp receipt) → Authorized admin verifies **100% of agreed total within 24 hours** (`verify_payment` locks `products` `FOR UPDATE`, converts hold, and decrements physical `stock_quantity`) → Fulfilment (`deliveries`) allows dispatch or studio pickup handover and records `delivered_at` or `collected_at`.
2. **Custom Fashion Flow**:
   - Authenticated customer submits inches measurements, `notification_preference` (active choice, no default; validated atomically against `profiles` contact fields), and private references → `POST /api/custom-requests` runs `create_custom_request(...)` (`TE-CUS-*`, `submitted`) + returns safe `wa.me` link.
   - Owner & customer negotiate scope, pricing, delivery, and payment arrangement (`full_upfront`, `deposit_and_balance`, or `instalments`) on WhatsApp → Admin records `agreement_versions` + `payment_schedule_items` → Customer confirms on website → Bank details displayed → Customer submits payment claims/proofs → Admin verifies milestones → Once **100% of agreed total is verified**, `in_production` unlocks.

### 5.3 Inventory Allocation, Concurrency Strategy & Strict 24-Hour Expiry Policy
- **Physical Stock Semantics (`products.stock_quantity`)**: `products.stock_quantity` represents **authoritative physical on-hand sellable stock** and is **never decremented while merely `'held'`** (preventing double-counting on expiry or verification). Physical `stock_quantity` decrements only once when 100% payment is verified (`verify_payment` converting `'held'` → `'converted'`).
- **Atomic Remaining Stock Calculation**: Every reservation creation and stock-changing RPC locks the `products` row (`SELECT ... FOR UPDATE` in canonical `product_id` order), excludes/expires stale holds (`expires_at <= now()`), and enforces `requested_quantity <= (stock_quantity - SUM(quantity of active, unexpired held reservations))`, backed by `uq_one_active_hold_per_one_of_one` for one-off items.
- **Automatic Release**: Every thrift reservation expires strictly **24 hours after creation** (`expires_at = created_at + 24 hours`), executed via scheduled Vercel Cron (`CRON_SECRET`) plus just-in-time PostgreSQL expiry checks inside availability/order RPCs.
- **No Pauses or Extensions**: Active WhatsApp chats, ongoing negotiations, unconfirmed quotes, pending customer replies, or unverified payment claims **never** pause, extend, or silently recreate a reservation.
- **Automated Availability Restoration Across All Unpaid Stages**: At `expires_at <= now()`, `release_expired_reservations()` expires **any** unpaid/unverified thrift order across `pending_whatsapp`, `negotiating`, `agreement_pending`, `agreement_confirmed`, and `payment_pending`, expires pending agreements, marks `inventory_reservations.status = 'expired'` with timestamps, and restores availability cleanly (without re-incrementing `stock_quantity`).
- **Customer Notification & Continued Negotiation**: Records `reservation_expired` in `communication_logs`, queues customer notification attempts honoring `notification_preference` (`notification_logs`), and shows an expiry banner on `/orders/[orderNumber]`. Admins may continue chatting on WhatsApp, but must never promise availability unless the item is `'active'` with available `remaining_stock` again and a new order is placed.

### 5.4 Privilege Isolation & Initial Admin Bootstrap
- **Public Clients Cannot Bootstrap**: `public.bootstrap_initial_admin()` uses `SECURITY DEFINER` with pinned `search_path = pg_catalog, public, auth`, explicitly revokes `EXECUTE` from `PUBLIC`, `anon`, and `authenticated`, and grants execution exclusively to `service_role`.
- **Single-Account Zero-Admin Guard**: Executed solely through server-only `service_role` tooling, promoting `seyontovisode2@gmail.com` inside a single transaction only when `email_confirmed_at IS NOT NULL` and zero admins exist, logging `admin.bootstrapped` in `admin_audit_logs`. Subsequent staff promotions use `public.grant_admin_role(...)`.

### 5.5 Thrift Order Payment Timing, Bank Details & Receipts Policy
- **Mandatory 100% Within 24 Hours (Delivery & Pickup)**: Every thrift order—whether courier delivery or studio pickup—requires **100% of the agreed total** (including agreed delivery fee) to be received and manually verified by an authorized admin **within the 24-hour reservation window**.
- **Prohibited Exceptions**: **Pay-on-pickup, pay-on-delivery, and partial-payment exceptions are strictly prohibited.**
- **Fulfilment Block**: Courier dispatch and studio pickup handover remain strictly blocked at UI, API, and DB layers until payment is `verified`.
- **Bank Details Visibility & Receipts**: Website bank transfer details are shown **only after** `agreement_confirmed` (never before confirmation and hidden if expired; never hardcoded in code/docs). Customers upload receipts into private `payment-proofs`, and admins may also record payment evidence received via WhatsApp (`recorded_by_admin_id`). Payment claims/receipts never auto-verify orders.

### 5.6 Custom Fashion Payment Policy (Kept Separate)
- **Scope**: Applies strictly to custom dressmaking and custom pattern drafting/production services.
- **Case-by-Case Arrangements**: Full upfront, deposit + balance, or staged instalments recorded in `agreement_versions` + `payment_schedule_items`, tracking agreed total, verified amounts, outstanding balance, deadlines, and verification status (`unpaid` | `partially_verified` | `fully_verified`).
- **100% Verification Before Production**: Production (`in_production`) remains strictly blocked until **100% of the agreed total is manually verified** by an authorized admin (`outstanding_balance_minor = 0`). Price/schedule amendments create a new `agreement_versions` row (`v2+`) requiring fresh confirmation (returning `status` to `'payment_pending'` if the new total exceeds verified payments).

### 5.7 Customer Notification Preferences & Provider Integration Boundary
- **Mandatory Active Selection**: Customers must actively pick `whatsapp_only`, `email_only`, or `both` (**NO default in SQL or UI**), and may update it later via `/account` or verified `/orders/[orderNumber]`. Selecting `email_only` or `both` requires an email address, and selecting `whatsapp_only` or `both` requires a valid E.164 WhatsApp number.
- **Business-Rule Independence**: Notification preferences and external delivery outcomes **never** affect order validity, 24-hour reservation expiry, payment deadlines, or return windows; the website customer portal remains authoritative.
- **Manual vs. Unselected Automated Providers**: Manual `wa.me` deep links remain separate from planned automated outbound WhatsApp Cloud API (including lost-link OTP delivery) and transactional email integrations. Neither external vendor is selected yet. All future automated dispatch attempts write to `notification_logs` (`queued` | `sent_to_provider` | `failed` | `skipped_no_provider`) without assuming delivery.

### 5.8 General Thrift Returns, Exchanges & Refunds Policy (No-Refund Default & 24-Hour Discretionary Exchange)
- **Strict No-Refund Default**: Ordinary thrift purchases carry a strict **no-refund** default policy; change of mind or dissatisfaction creates no automatic refund entitlement. Refunds occur only by voluntary owner exception.
- **24-Hour Deadline & Item-Level Evidence**: Item-level exchange requests (`order_item_id NOT NULL`) must be submitted within **24 hours of delivery or collection** (`COALESCE(delivered_at, collected_at) + 24 hours`) with clear photographic evidence uploaded to the private `return-evidence` bucket. Submissions lacking photos are blocked; evidence access is restricted strictly to the order-owning customer and authorized admins via server-signed URLs.
- **Manual Owner Discretion & Returned Stock Handling**: Owner reviews photos, replacement availability, and returned item condition. Approved refunds/exchanges execute manually outside the website (`completed_externally`); returned one-of-one garments are **never automatically reactivated** and require manual admin inspection (`draft` / keep unavailable / `archived`).
- **Pre-Order Visibility & Legal Review Flag**: Policy displayed before order submission (`returns_policy_acknowledged_at`); applicable consumer-protection statutory requirements are **flagged for legal compliance review** without inventing statutory exceptions.

### 5.9 Separate Policy: Items Significantly Different from Advertised Description
- **Explicit Separation**: Complaints that an item is significantly different from its advertised description are recorded under `claim_category = 'significantly_different_from_description'` (`request_type = 'misdescribed_item'`, `order_item_id NOT NULL`), keeping the general no-refund/discretionary-exchange baseline intact.
- **24h Window, Photos & Original Listing Review**: Must be reported within 24 hours of delivery/collection (late reports flagged via `is_late_submission`) with mandatory clear photos. Owner reviews the immutable purchase-time listing snapshot (`original_product_id`, `original_listing_snapshot`) side-by-side with submitted photos and manually determines an **owner-approved exchange**, **owner-approved refund** (off-website), or **decline**—with zero auto-approvals and legal compliance flagged for review.
