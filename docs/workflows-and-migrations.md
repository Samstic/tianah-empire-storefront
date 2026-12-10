# TIANAH EMPIRE — Business Workflows & Database Migration Conventions

> **Document Status**: Phase 1 Reconciled Workflows & Migration Rules (Awaiting Formal Owner Approval).  
> **Master Specification**: Synchronized with `TIANAH_EMPIRE_ARCHITECTURE.md` (Single Source of Truth).  
> **Existing Workspace State**: No SQL migrations or application workflow code exist yet.

---

## 1. Thrift Product Lifecycle & Returned Garment Handling

Curated thrift items are one-of-one (`is_one_of_one = true`, `stock_quantity = 1`) and priced in NGN.

```text
draft ──(admin publish)──▶ active ──(24h checkout hold)──▶ reserved ──(100% payment verified ≤24h)──▶ sold
  ▲                           ▲                                │                                     │
  │                           └────(24h expired / cancelled)───┘                                     │
  ├─────────────(manual post-return admin inspection -> re-list as draft)────────────────────────────┤
  └──────────────────────────────────(admin archive)─────────────────────────────────────────────────▼
                                                                                                  archived
```

- `draft`: Admin preparation or post-return inspection staging; requires title, listed NGN price, size, condition grade, and primary photo before publishing.
- `active`: Available to reserve/order on storefront.
- `reserved`: Locked for 24 hours when an order request is submitted; unavailable to other shoppers.
- `sold`: Finalized after confirmed agreement and 100% verified payment within 24 hours.
- `archived`: Retired while preserving `order_items` history.
- **Returned One-of-One Thrift Garment Lifecycle**: A returned one-of-one thrift garment is **never automatically reactivated** (`status = 'active'`) upon return approval or external completion. After physically receiving and inspecting the returned garment, an authorized admin manually selects in `/admin/products` (logged to `admin_audit_logs`): **Re-list** (transition to `'draft'` for updated photos/condition review prior to re-publishing `'active'`), **Keep unavailable**, or **Archive** (`'archived'`).

---

## 2. 24-Hour Thrift Inventory Reservation & Automatic Expiry Rules

1. **Authoritative Physical Stock & Reservation Allocation**:
   - `products.stock_quantity` represents **physical on-hand sellable stock** and is **never decremented while merely `'held'`** (preventing double-counting). It decrements atomically only when `verify_payment()` converts a hold upon 100% verified payment.
   - Submitting an order executes `create_order_with_reservation` (sorted by `product_id`, acquiring `SELECT ... FOR UPDATE` on `products`), releases/excludes overdue holds (`expires_at <= now()`), computes `remaining_stock = products.stock_quantity - COALESCE(SUM(quantity of active, unexpired held reservations), 0)`, and rejects (`409 Conflict`) if `requested_quantity > remaining_stock` (backed by `uq_one_active_hold_per_one_of_one` for one-of-one items). For `is_one_of_one = true`, `products.status` becomes `'reserved'`; for multi-stock items, `products.status` remains `'active'` while physical `stock_quantity > 0`.
   - Every stock-changing operation (`update_product_stock`, `verify_payment`, `release_expired_reservations`, `create_order_with_reservation`) uses the same `SELECT ... FOR UPDATE` lock on `products`.
2. **Strict Non-Extension Rule**:
   - Active WhatsApp conversations, ongoing negotiations, unconfirmed quotes, pending customer replies, and unverified payment claims **must never** pause, reset, or extend the 24-hour countdown (`expires_at = created_at + interval '24 hours'`).
   - Neither admins nor background jobs may silently extend or recreate an expired reservation.
3. **Serverless Execution (Vercel Cron + Inline DB Guard)**:
   - A `vercel.json` Cron Job invokes `POST /api/internal/cron/release-reservations` (`Authorization: Bearer <CRON_SECRET>`) every 5–15 minutes to execute `public.release_expired_reservations()`.
   - Additionally, storefront availability queries and order/agreement/payment RPCs lock/filter against `expires_at > now()` inside PostgreSQL so expired holds immediately stop consuming `remaining_stock` and never accept late payments between cron ticks.
4. **Automatic Release Across All Unpaid Stages**:
   - Upon reaching `expires_at <= now()` without verified payment conversion, `release_expired_reservations()` atomically marks **any** unpaid/unverified thrift order across `pending_whatsapp`, `negotiating`, `agreement_pending`, `agreement_confirmed`, and `payment_pending`:
     - Records `inventory_reservations.status = 'expired'`, `expired_at = now()`, `resolved_at = now()`.
     - Records `orders.status = 'expired'`, `orders.expired_at = now()`, and marks pending `agreements.status = 'expired'`.
     - Restores `products.status` to `'active'` for one-of-one items (without erroneously adding to `stock_quantity`, since holds never decremented it), making the released quantity immediately available to other shoppers provided it has not otherwise been sold or held.
5. **Customer Expiry Notification & Continued Negotiation**:
   - Logs `reservation_expired` to `communication_logs`, displays an expiry banner on `/orders/[orderNumber]`, and queues customer notification attempts respecting `notification_preference` in `notification_logs` (stamping `expiry_notified_at`).
   - The owner may continue chatting on WhatsApp, **but must not promise availability** unless the item is verified `'active'` with positive `remaining_stock` again—requiring a fresh order request rather than extending the expired one.
6. **Planned Concurrency Acceptance Scenarios *(To Be Tested Upon Phase 2/6 Implementation — Not Yet Executed)***:
   - Two simultaneous requests for 3 units when `stock_quantity = 5` → first reserves 3 (`remaining_stock = 2`), second fails cleanly.
   - Two simultaneous requests for the final available unit → first succeeds, second fails.
   - Reservation expiring while another shopper requests the released quantity → expired hold excluded/released cleanly without double-counting; new request succeeds.
   - Requesting more units than `remaining_stock` → rejected atomically with zero reservation insert.
   - Multiple concurrent reservations summing to exact `stock_quantity` (e.g., `2 + 2 + 1 = 5`) → all succeed sequentially under `FOR UPDATE`, next request fails (`remaining_stock = 0`).

---

## 3. Guest-Capable Thrift Order, Access Recovery & 100% 24h Payment Lifecycle

```text
pending_whatsapp ──▶ negotiating ──▶ agreement_pending ──▶ agreement_confirmed ──▶ payment_pending ──▶ payment_verified ──▶ in_fulfilment ──▶ dispatched / ready_for_pickup ──▶ delivered / collected ──▶ completed
       │                  │                  │                      │                     │
       └──────────────────┴──────────────────┴──────────────────────┴─────────────────────┴──▶ expired (24h auto-release) / cancelled (releases hold)
```

### Step-by-Step Flow
1. **Pre-Order Disclosures, Notification Choice & Hold Creation (No Registration Required)**:
   - Before order submission, the storefront clearly displays the **Thrift No-Refund, 24-Hour Discretionary-Exchange & Misdescribed-Item Policies** (`returns_policy_acknowledged_at NOT NULL`).
   - Customer supplies valid contact details, actively selects `notification_preference` (`whatsapp_only` -> valid E.164 WhatsApp; `email_only` -> valid email; `both` -> both valid — **no default**), and selects `delivery` vs. `pickup`.
   - Submission locks `products` (`FOR UPDATE`), verifies `requested_quantity <= remaining_stock`, reserves units for 24 hours without decrementing physical `stock_quantity`, generates `TE-ORD-*` + `order_access_tokens` (`scope = 'order_portal'`), sets an HMAC-SHA256 `HttpOnly` portal cookie, displays the immediate secure link (+ email copy if supplied & provider configured), and generates a safe `wa.me` link.
2. **Lost-Link Recovery (`/orders/recover`)**: If a guest loses their immediate portal link, they recover access by entering `order_number` + verifying ownership of their registered WhatsApp number via a single-use OTP challenge (`order_recovery_challenges`: 10-minute TTL, 5-attempt cap, single-use `consumed_at`), with zero private order data exposed prior to verification.
3. **WhatsApp Negotiation & Versioned Agreement (`v1`)**: Customer and owner agree on final NGN price, delivery vs. pickup method, quoted delivery fee, and expected date on WhatsApp. Admin records `agreement_versions` (`v1`, `payment_arrangement = 'full_upfront'`) while the hold is still active (`agreement_pending`).
4. **Customer Confirms via Secure Website Portal**: Customer opens `/agreements/review/[token]` (exchanging into HMAC `HttpOnly` cookie via `/api/orders/access`) or `/account`, reviews the NGN breakdown, and clicks **Confirm Agreement** (`agreement_confirmed`).
5. **Post-Confirmation Bank Details & Payment Evidence**: Website bank transfer details are revealed **only after** `agreement_confirmed` (and hidden if expired). Customers upload transfer receipts (`payment-proofs`) via `/orders/[orderNumber]`; admins may also upload WhatsApp-received payment evidence (`recorded_by_admin_id`). Claims/receipts never auto-verify orders or pause the 24-hour clock.
6. **Mandatory 100% Upfront Payment Verification Within 24 Hours (Delivery & Pickup)**:
   - Every thrift order (both courier delivery and studio pickup) requires **100% of the agreed total** received and manually verified by an authorized admin **within the 24-hour reservation window** (`CHECK (order_id IS NULL OR payment_type = 'full')`).
   - **Pay-on-pickup, pay-on-delivery, and partial-payment exceptions are NOT permitted.**
   - Courier dispatch and studio pickup handover are strictly prohibited until payment is verified (`verify_payment()` locks `products` `FOR UPDATE`, converts reservation → `'converted'`, decrements physical `products.stock_quantity`, and shifts status to `'sold'` when `0`).
7. **Fulfilment & Receipt Timestamp**: Verified orders proceed through `deliveries`, stamping `delivered_at` (`'delivered'`) or `collected_at` (`'collected'`), which starts the 24-hour post-delivery/collection exchange & complaint window.

---

## 4. Custom Fashion Request Lifecycle (Mandatory Registration, Separate Payment Policy)

```text
submitted ──▶ negotiating ──▶ agreement_pending ──▶ agreement_confirmed ──▶ payment_pending ──▶ in_production ──▶ fitting_ready ──▶ ready_for_delivery ──▶ completed
    │             │                  │                      │                     │
    └─────────────┴──────────────────┴──────────────────────┴─────────────────────┴──▶ declined / cancelled
```

### Step-by-Step Flow
1. **Registration & Intake**: Authenticated customer submits `service_type` (`custom_dressmaking` | `pattern_drafting`), `deliverable_type` (`physical_garment`, `digital_pattern`, `physical_pattern`, or `digital_and_physical_pattern`), measurements strictly in **inches (`in`)**, active `notification_preference` (**no default**), fabric/style brief, target date, and private inspiration images (`custom-references`). `POST /api/custom-requests` runs `create_custom_request(...)`, locking the customer's `profiles` row `FOR UPDATE`, persisting any updated contact fields, and enforcing `whatsapp_only` (valid E.164 WhatsApp), `email_only` (valid email), or `both` (both valid) before inserting `custom_requests`.
2. **WhatsApp Negotiation**: System generates `TE-CUS-*` and safe `wa.me` link (zero measurements/addresses/tokens in URL). Owner and customer negotiate pricing, fabric sourcing, amendments, production timeline, delivery, and payment arrangement (`full_upfront`, `deposit_and_balance`, or `instalments`) case by case.
3. **Versioned Quote, Payment Schedule & Bank Details**: Admin records `agreement_versions` (`v1`) + `payment_schedule_items` (milestone amounts & due dates). Customer confirms on website (`agreement_confirmed`), unlocking post-confirmation bank transfer details.
4. **Custom Fashion Payment Policy & 100% Production Gate**:
   - Applies strictly to dressmaking and custom fashion production services.
   - Customer submits payment claims/proofs (`claimed` | `proof_submitted` — never auto-paid); admins may also attach WhatsApp payment evidence (`recorded_by_admin_id`).
   - Tracks agreed total NGN price, payment schedule, verified amounts received (`amount_verified_minor`), outstanding balance (`outstanding_balance_minor`), deadlines, and verification status (`unpaid` | `partially_verified` | `fully_verified`).
   - **Critical Gate**: Regardless of whether deposits or instalments were negotiated, **production (`in_production`) remains strictly blocked until 100% of `total_agreed_minor` is received (`outstanding_balance_minor = 0`) and manually verified (`fully_verified`) by an authorized administrator**.
5. **Amendments & Post-Production Balance Rule**: Scope, price, or schedule revisions append `agreement_versions` (`v2+`) requiring fresh customer confirmation. If an amendment increases `agreed_total_minor` above `amount_verified_minor` on an already `'in_production'` request, `confirm_agreement_version()` transitions `status` back to `'payment_pending'` (pausing progression) until 100% of the updated balance is verified.
6. **Deliverables**: Dressmaking tracks `fitting_ready` → dispatch/pickup in `deliveries`; pattern drafting uploads digital deliverables to private `pattern-deliverables` (`digital_delivered`), dispatches physical patterns (`dispatched`), or both.

---

## 5. Agreement Version History Rules

- Every quote, revision, payment-schedule change, or amendment creates a new row in `agreement_versions` (`version_number = 1, 2, 3...`) with its associated `payment_schedule_items`.
- Previous versions are **never overwritten or deleted**.
- Submitting a revised quote marks any prior `'pending'` version as `'superseded'` and resets `agreements.status = 'pending_customer_confirmation'` until the customer confirms the latest version.
- Confirmed versions are permanently frozen for auditability.

---

## 6. Manual Payment Verification Workflow

1. Customer sends NGN transfer (or studio prepayment for thrift) and submits claim details/receipt on the portal (`payments.status = 'claimed' | 'proof_submitted'`), or admin attaches WhatsApp payment evidence (`recorded_by_admin_id`).
2. **Critical Rule**: Payment claims and receipts are **never** verified payments. No code path may automatically mark a payment, order, or custom request as paid.
3. Only an authorized administrator (`profiles.role = 'admin'`) checks bank settlement externally and invokes `verify_payment()`, recording `verified_by_admin_id`, `verified_at`, updating ledgers, and writing `admin_audit_logs`.
4. For thrift orders, `verify_payment()` enforces 100% settlement within 24 hours; for custom fashion, partial milestones move status to `'partially_verified'` while keeping `in_production` blocked until 100% (`'fully_verified'`).

---

## 7. Thrift Returns, Exchanges, Refunds & Misdescribed-Item Workflows

```text
submitted ──▶ under_review ──▶ approved_exchange / approved_refund_exception / approved_misdescribed_exchange / approved_misdescribed_refund ──▶ completed_externally
    │              │
    └──────────────┴──▶ declined / cancelled
```

### 7.1 General Thrift Returns, Exchanges & Refunds Policy (No-Refund Default)
1. **Strict No-Refund Default**: Ordinary thrift purchases carry a strict **no-refund** default policy; change of mind or dissatisfaction creates zero automatic refund entitlement. This baseline remains intact alongside Section 7.2.
2. **Pre-Order Visibility**: Policies are shown clearly on `/shop/[slug]`, Cart Drawer, `/request-order`, and `/policies/returns` before order submission (`returns_policy_acknowledged_at`).
3. **24-Hour Item-Level Exchange Window**: Item-level exchange requests (`order_item_id NOT NULL`, composite-FK validated) must be submitted within **24 hours after delivery or collection** (`COALESCE(deliveries.delivered_at, deliveries.collected_at) + 24 hours`). Late requests are flagged (`is_late_submission = true`) and may be rejected.
4. **Mandatory Photographic Evidence & Secure Upload**: Requires clear photograph(s) uploaded via `POST /api/uploads/sign` → private `return-evidence` bucket → `submit_thrift_return_request`. Submissions lacking photos are blocked (`evidence_count >= 1`). Access is restricted strictly to the order owner/verified guest session and authorized admins.
5. **Owner-Only Review, Off-Website Settlement & Manual Stock Inspection**: Refunds occur only by voluntary owner exception; exchanges depend on replacement availability and returned item condition. Never auto-approved. All payouts/exchanges happen manually off-website (`completed_externally`), and returned one-of-one garments **never auto-reactivate** (admins manually inspect and transition to `'draft'`, keep unavailable, or `'archived'`).
6. **Legal Compliance Review Flag**: Do not invent statutory or legal exceptions; applicable consumer-protection requirements are flagged for formal legal compliance review.

### 7.2 Separate Workflow: Items Significantly Different from Advertised Description
1. **Explicit Separation**: Classified distinctly as `claim_category = 'significantly_different_from_description'` (`request_type = 'misdescribed_item'`, `order_item_id NOT NULL`), separate from ordinary `change_of_mind` / `general_exchange` requests.
2. **24-Hour Window & Mandatory Clear Photographs**: Reported within 24 hours of delivery/collection (`is_late_submission` flagged if late) with mandatory photos in `return-evidence`.
3. **Side-by-Side Original Listing & Evidence Review**: Captures immutable `original_product_id` and `original_listing_snapshot` from `order_items` for owner comparison against submitted complaints and photos.
4. **Owner-Determined Resolution**: Owner determines `approved_misdescribed_exchange`, `approved_misdescribed_refund` (off-website), or `declined`, recording full audit timestamps, reason, approved NGN amount, and `decided_by_admin_id`. Zero auto-approvals; statutory rules flagged for legal compliance review.

---

## 8. Customer Notification Preferences & Provider Integration Boundary

1. **Uniform Active Selection Across Thrift & Custom Intake**: Customers must actively select `whatsapp_only`, `email_only`, or `both` with **no pre-selected default** in SQL or UI on both `orders` and `custom_requests` (`whatsapp_only` requires valid E.164 WhatsApp; `email_only` requires valid email; `both` requires both valid). Missing or invalid required contact details block submission server-side and in PostgreSQL (`create_custom_request` + `custom_requests`/`profiles` triggers). Customers may update preferences/contact methods later via `/account` or `/orders/[orderNumber]`, and `profiles` triggers block clearing a contact method while active custom requests depend on it.
2. **Independence from Core Validity**: Delivery failures or preference choices never alter order validity, 24-hour reservation expiry, payment timing rules, or return deadlines; the website portal remains authoritative.
3. **Manual `wa.me` vs. Unselected Automated Providers**: Manual `wa.me` deep links are operational in the spec, while automated outbound WhatsApp Cloud API messages (including `/orders/recover` OTP delivery) and transactional emails remain deferred to Phase 2/4 provider selection. Future attempts write to `notification_logs` (`queued` | `sent_to_provider` | `failed` | `skipped_no_provider`) and never equate sending with confirmed customer receipt.

---

## 9. Initial Administrator Bootstrap Workflow & Migration Conventions *(Future Phase 2 Work)*

1. **Protected One-Time Admin Bootstrap Workflow**:
   - Public user signup always creates `role = 'customer'`. After `seyontovisode2@gmail.com` registers and confirms their Auth email (`email_confirmed_at IS NOT NULL`), privileged server-side execution (`service_role` only; `REVOKE ALL ... FROM PUBLIC, anon, authenticated`) invokes `public.bootstrap_initial_admin()` once to atomically promote that verified account when zero admins exist, appending `admin.bootstrapped` to `admin_audit_logs`.
   - Any repeat, unverified, or unauthorized call fails cleanly without modifying privileges; future staff promotions use `public.grant_admin_role(...)`.
2. **Supabase CLI Only *(No Migrations Created Yet)***: All future schema work will live in sequential `supabase/migrations/YYYYMMDDHHMMSS_<snake_case_description>.sql` files once Phase 1 is formally approved; zero manual Dashboard schema drift.
3. **Migration Ordering**:
   1. Extensions/helpers (`set_updated_at`) & `profiles` + contact triggers + `prevent_role_escalation` + `is_admin()`
   2. `categories`, `products`, `product_images`, `customer_measurements`
   3. `orders`, `order_items`, `inventory_reservations` (`is_one_of_one` unique hold index + active held covering index), `order_access_tokens`, `order_recovery_challenges`
   4. `custom_requests` (contact-validation trigger), `custom_request_attachments`
   5. `agreements`, `agreement_versions` (immutability trigger + deferred `current_version_id` FK), `payment_schedule_items`
   6. `payments` (composite FK + verification trigger), `deliveries`, `thrift_return_requests` (composite item FK + snapshot constraints), `thrift_return_evidence`, `communication_logs`, `notification_logs`, `admin_audit_logs`
   7. Storage buckets (`product-media` + 4 private signed-URL buckets)
   8. Atomic RPCs + privilege-revoked/`service_role`-granted `bootstrap_initial_admin()` + `grant_admin_role()`
4. **Immutable Merged Migrations & Coupled Security**: Never edit merged migrations; enable RLS and define policies inside the same `CREATE TABLE` migration.
5. **Type Sync & Rollback**: Regenerate `src/types/database.ts` via `supabase gen types typescript` after every migration. Production uses forward-compensating migrations (`YYYYMMDDHHMMSS_revert_<change>.sql`) with documented PR rollback plans.
