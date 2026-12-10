# TIANAH EMPIRE — Phase 1 Targeted Architecture Correction Report

> **Project**: TIANAH EMPIRE (`Samstic/tianah-empire-storefront`)  
> **Review Date**: `2026-12-10`  
> **Phase Status**: Phase 1 — Architecture & Technical Foundation Review (Targeted Corrections `C-7` through `C-10` Completed in Documentation)  
> **Phase 2 Implementation Status**: **Blocked** pending formal Phase 1 owner approval (zero Next.js application code, dependencies, SQL migrations, or runtime configurations created or modified)  
> **Master Specification**: `/TIANAH_EMPIRE_ARCHITECTURE.md`

---

## 1. Review Date & Audit Scope

- **Review & Correction Date**: `2026-12-10`
- **Scope**: Strict **documentation-only** targeted correction of independent review findings **`C-7`**, **`C-8`**, **`C-9`**, and **`C-10`** across the master architecture specification and all five supporting domain documents in `/docs/`.
- **Preserved Constraints**: All previously confirmed owner decisions (Decisions 1–4), business policies, WhatsApp-first architecture, NGN kobo pricing, inches-only custom measurements, independently owned Supabase backend, Vercel hosting + Cron, and `seyontovisode2@gmail.com` initial administrator governance were preserved unchanged. No new business policies were introduced, no application code or SQL migrations were written or executed, and no vendor choices were invented.

---

## 2. Source Documents & Workspace Files Inspected

All six core Phase 1 specification documents, prior Phase 1 reports, and workspace root files were physically inspected on disk:

1. `/TIANAH_EMPIRE_ARCHITECTURE.md` *(Master Source of Truth)*
2. `/docs/architecture.md`
3. `/docs/database-schema.md`
4. `/docs/security-and-rls.md`
5. `/docs/workflows-and-migrations.md`
6. `/docs/ai-coding-rules.md`
7. `/TIANAH_EMPIRE_PHASE_1_RECONCILIATION_REPORT.md` *(inspected for baseline reconciliation context)*
8. `/TIANAH_EMPIRE_PHASE_1_REVIEW.md` *(left intact as historical pre-reconciliation snapshot)*
9. Workspace root (`README.md`, `package.json`, `server.mjs`) *(verified intact; zero `src/`, `supabase/`, `.env*`, or `vercel.json` files exist yet)*

---

## 3. Targeted Findings Checked & How Each Was Resolved

### `C-7` — Multi-Stock Reservation Concurrency & Physical Stock Semantics

- **Issue Checked**: A simple `stock_quantity >= requested_quantity` check risks overselling multi-stock items (`is_one_of_one = false`) under concurrent requests by ignoring active holds, and needed unambiguous single-source semantics for `products.stock_quantity`, expiry exclusion, row-level locking across all stock-mutating RPCs, and explicit concurrency acceptance test scenarios.
- **Architectural Resolution**:
  1. **Unambiguous `products.stock_quantity` Semantics**: Defined `products.stock_quantity` everywhere as **authoritative physical on-hand sellable stock**. Active `'held'` reservations **never decrement** `products.stock_quantity` (eliminating double-counting on creation, expiry, or verification). `products.stock_quantity` decrements atomically **only once** when `public.verify_payment(...)` converts `'held'` → `'converted'` upon 100% verified payment, setting `products.status = 'sold'` only when `stock_quantity = 0`.
  2. **Consistent `SELECT ... FOR UPDATE` Row Locking**: Mandated locking parent `products` rows (`SELECT ... FOR UPDATE` in canonical `product_id` order to prevent deadlocks) across every reservation and stock-changing RPC: `create_order_with_reservation`, `verify_payment`, `release_expired_reservations`, and `update_product_stock`.
  3. **Atomic Remaining Availability Formula & Index**:
     - Added partial covering index `idx_reservations_product_held_active ON public.inventory_reservations (product_id, expires_at) INCLUDE (quantity) WHERE status = 'held'`.
     - Inside the product row lock, RPCs sweep/exclude overdue holds (`expires_at <= now()`) and enforce:
       `remaining_stock = products.stock_quantity - COALESCE((SELECT SUM(quantity) FROM public.inventory_reservations WHERE product_id = $1 AND status = 'held' AND expires_at > now()), 0)`
       rejecting with `409 Conflict` whenever `requested_quantity > remaining_stock`.
     - `public.update_product_stock(...)` uses the same `FOR UPDATE` lock and blocks lowering physical `stock_quantity` below currently committed active unexpired holds.
  4. **One-of-One Constraint Preserved**: Kept `uq_one_active_hold_per_one_of_one ON public.inventory_reservations (product_id) WHERE status = 'held' AND is_one_of_one = true` intact alongside `CHECK (NOT is_one_of_one OR stock_quantity <= 1)` and `CHECK (NOT is_one_of_one OR quantity = 1)`.
  5. **Five Required Concurrency Acceptance Scenarios Documented** *(marked Not Yet Executed)*:
     - Simultaneous requests for 3 units when `stock_quantity = 5` (one succeeds, `remaining_stock = 2`; second fails cleanly).
     - Simultaneous requests for the final available unit (`stock_quantity = 1` or `remaining_stock = 1`).
     - Reservation expiring (`expires_at <= now()`) while another customer requests the released quantity (excluded/released cleanly without double-counting `stock_quantity`).
     - Requesting more units than `remaining_stock` (e.g., 4 requested when 5 physical and 2 held → rejected with zero stock mutation).
     - Multiple concurrent reservations summing to exact `stock_quantity` (e.g., 2 + 2 + 1 = 5 → all succeed sequentially under `FOR UPDATE`; next fails; verified payments decrement physical `stock_quantity` once).

### `C-8` — Custom Request Email & WhatsApp Contact Validation Consistency

- **Issue Checked**: Thrift `orders` had explicit PostgreSQL `CHECK` constraints matching `notification_preference` against contact columns, whereas `custom_requests` relied on referenced `profiles` contact fields (`email`, `whatsapp_number`) without equivalent PostgreSQL-enforced validation or protection against clearing needed contact channels while active custom requests existed.
- **Architectural Resolution**:
  1. **Single Customer Source of Truth Preserved**: Retained `custom_requests.customer_id NOT NULL REFERENCES public.profiles(id)` without duplicating `customer_email` or `customer_whatsapp` columns onto `custom_requests`.
  2. **Uniform Contact Rules Across `orders`, `custom_requests`, and `profiles`**:
     - `notification_preference IN ('whatsapp_only', 'email_only', 'both')` (**mandatory active selection; NO default in SQL or UI**).
     - `whatsapp_only` → valid E.164 `whatsapp_number` (`^\+[1-9][0-9]{7,14}$`) required.
     - `email_only` → valid `email` (`^[^@\s]+@[^@\s]+\.[^@\s]+$`) required.
     - `both` → both valid E.164 WhatsApp number and valid email required.
  3. **Database + Server Parity Enforcement**:
     - Added explicit E.164 WhatsApp and email format `CHECK` constraints on both `orders` and `profiles` (`profiles` also validates `profiles.notification_preference` against `profiles.email` / `profiles.whatsapp_number`).
     - Defined `public.create_custom_request(...)` to lock the customer's `profiles` row (`FOR UPDATE`), persist any submitted contact updates, validate `notification_preference` against the locked `profiles` contact fields, and insert `custom_requests` + attachments atomically.
     - Added PostgreSQL `BEFORE INSERT OR UPDATE OF notification_preference, customer_id` validation trigger on `custom_requests` and `BEFORE UPDATE` clearing-protection trigger on `profiles` preventing nulling/clearing `email` or `whatsapp_number` while active `custom_requests` (`submitted` through `in_production`) or `profiles.notification_preference` depend on that channel.
     - Documented explicit acceptance test coverage (marked *Not Yet Executed*) for both `orders` and `custom_requests`.

### `C-9` — Initial Admin Bootstrap Execution Permissions & Privilege Isolation

- **Issue Checked**: PostgreSQL functions created in `public` inherit default `EXECUTE` privileges to `PUBLIC` (exposed via Supabase PostgREST `/rest/v1/rpc/*` to `anon` and `authenticated` callers unless explicitly revoked). `bootstrap_initial_admin()` lacked explicit `REVOKE`/`GRANT` documentation and deployment/permission test specification.
- **Architectural Resolution**:
  1. **Explicit PostgreSQL Privilege Revocation & Grant**: Specified in master and supporting docs that `public.bootstrap_initial_admin()` uses `SECURITY DEFINER` strictly as required (with `SET search_path = pg_catalog, public, auth`) and **must** execute:
     - `REVOKE ALL ON FUNCTION public.bootstrap_initial_admin() FROM PUBLIC, anon, authenticated;`
     - `GRANT EXECUTE ON FUNCTION public.bootstrap_initial_admin() TO service_role;`
  2. **Vercel + Supabase Server Isolation**: Documented that `SUPABASE_SERVICE_ROLE_KEY` resides strictly in server-only runtime (`src/lib/supabase/admin.ts` with `import "server-only";`); browser clients (`NEXT_PUBLIC_SUPABASE_ANON_KEY`, whether `anon` or `authenticated`) cannot invoke `bootstrap_initial_admin()`.
  3. **Atomic Transactional & Guard Controls Preserved**: Inside a single transaction with `pg_advisory_xact_lock(...)`, requires `lower(email) = 'seyontovisode2@gmail.com'`, `email_confirmed_at IS NOT NULL`, and `NOT EXISTS (SELECT 1 FROM public.profiles WHERE role = 'admin')`; promotes `role = 'admin'`; inserts `admin.bootstrapped` into `admin_audit_logs`; and permanently self-locks afterward. Public signup (`handle_new_user`) stays strictly locked to `'customer'`, and subsequent staff promotions use audited `public.grant_admin_role(target_profile_id, reason)`.
  4. **Explicit Bootstrap Permission Tests Documented** *(Not Yet Executed)*: Verify `anon` and `authenticated` browser callers (including authenticated `seyontovisode2@gmail.com`) receive permission-denied errors, while server `service_role` succeeds once only when confirmed and zero admins exist.

### `C-10` — Cross-Document Consistency & Reference Cleanup

- **Issue Checked**: Two internal reference discrepancies inside `TIANAH_EMPIRE_ARCHITECTURE.md` (`Section 15` references instead of `Section 11`, and an outdated folder-tree comment stating `docs/` were "to be synced post-Phase 1"), plus minor section alignment and `docs/architecture.md` guest ordering/subheading numbering during updates.
- **Architectural Resolution**:
  1. Fixed both `Section 15` references in `TIANAH_EMPIRE_ARCHITECTURE.md` (lines 18 and 209) to point accurately to `Section 11`.
  2. Updated `TIANAH_EMPIRE_ARCHITECTURE.md` Section 4 folder tree (`docs/` comment) to reflect that all five supporting specs in `docs/` are synchronized with the master specification for Phase 1 review.
  3. Cleaned up `docs/architecture.md` Section 4.1 (replacing stale "locks one-of-one stock" phrasing with `create_order_with_reservation` `FOR UPDATE` / `remaining_stock` / contact-validation parity) and corrected Section 5 subheading numbering (`5.1` through `5.9`, resolving a duplicate `5.4` heading).
  4. Executed cross-document `grep` verification across `TIANAH_EMPIRE_ARCHITECTURE.md` and all five `docs/*.md` files confirming zero remaining stale references (`Section 15`, `to be synced`, `agreement_access_tokens`, `uq_one_active_hold_per_product`, `foldername`, `cash_on_pickup`, `pos_on_pickup` in active specs) and unified terminology (`remaining_stock`, `create_custom_request`, `update_product_stock`, `bootstrap_initial_admin`, `service_role` `REVOKE`/`GRANT`).

---

## 4. Every File Modified & Created

| File | Action | Exact Scope & Sections Updated |
| :--- | :--- | :--- |
| **`/TIANAH_EMPIRE_ARCHITECTURE.md`** | **Modified** | Classification Legend (`Section 11`), §2.1 (`FOR UPDATE` + `remaining_stock`), §3.2, §4 (`docs/` sync status), §5 (`#4`, `#8`, `Section 11`), §6.3 (`profiles`, `products`, `orders`, `inventory_reservations` + `idx_reservations_product_held_active`, `custom_requests` triggers), §6.4 (`bootstrap_initial_admin`, `create_order_with_reservation` 7-step flow, `create_custom_request`, `update_product_stock`, `verify_payment`, `release_expired_reservations`), §7.1 (illustrative `REVOKE`/`GRANT` SQL + privacy), §8.2–8.3, §10 (concurrency, bootstrap, & contact acceptance scenarios). |
| **`/docs/architecture.md`** | **Modified** | §4.1 (guest thrift `FOR UPDATE`/`remaining_stock`/contact validation & registered `create_custom_request` parity), §5.2–5.3 (physical stock semantics & multi-stock lock flow), new §5.4 (`Privilege Isolation & Initial Admin Bootstrap`), and cleanly renumbered §5.5–§5.9. |
| **`/docs/database-schema.md`** | **Modified** | §3.1 (`profiles` contact `CHECK`s & active-request clearing guard), §3.3 (`products.stock_quantity` physical stock rule), §3.4 (`orders` contact `CHECK`s, `inventory_reservations` `idx_reservations_product_held_active` + `remaining_stock` formula), §3.5 (`custom_requests` atomic validation triggers & RPC), and §4 (`bootstrap_initial_admin` `REVOKE`/`GRANT`, 7-step `create_order_with_reservation`, `create_custom_request`, `update_product_stock`, `verify_payment`, `release_expired_reservations`). |
| **`/docs/security-and-rls.md`** | **Modified** | §1.1 (illustrative `REVOKE ALL ... FROM PUBLIC, anon, authenticated` + `GRANT EXECUTE ... TO service_role`, advisory lock & Vercel/Supabase isolation), §1.4 (`FOR UPDATE` locking + `remaining_stock` across all stock RPCs), and §4 (uniform Zod + PostgreSQL `orders`/`custom_requests`/`profiles` contact validation & protection). |
| **`/docs/workflows-and-migrations.md`** | **Modified** | §2 (physical `stock_quantity` semantics, `FOR UPDATE` locking, `remaining_stock`, 5 planned concurrency acceptance scenarios), §3 & §4 (`create_order_with_reservation` & `create_custom_request`), §8 (uniform contact validation across thrift & custom intake), and §9 (privilege-revoked `bootstrap_initial_admin()` workflow + step 8 migration note). |
| **`/docs/ai-coding-rules.md`** | **Modified** | §1 rule #7 (uniform Zod + DB contact validation), §2 rules #1 & #8 (explicit `REVOKE`/`GRANT` on `bootstrap_initial_admin()`; never check `stock_quantity >= qty` without subtracting active holds or skip `FOR UPDATE`), §5 (explicit bootstrap permission, contact validation, and 5 concurrency acceptance criteria marked *Not Yet Executed*), and §6. |
| **`/TIANAH_EMPIRE_PHASE_1_CORRECTION_REPORT.md`** | **Created** | This formal Phase 1 targeted correction audit report and verification checklist. |

---

## 5. Remaining Inconsistencies & Unresolved Questions

- **Remaining Cross-Document Inconsistencies**: **None.** Verified by disk audit across `TIANAH_EMPIRE_ARCHITECTURE.md` and all five `docs/*.md` files.
- **Unresolved Owner / Legal / Technical Decisions** *(intentionally left open in `TIANAH_EMPIRE_ARCHITECTURE.md` §11—never invented by engineering)*:
  1. **Legal Compliance Review**: Formal pre-launch legal review of the Thrift No-Refund Default, 24-Hour Discretionary Exchange, and 24-Hour Misdescribed-Item Policies under applicable consumer-protection regulations.
  2. **Transactional Email Provider Selection** *(Unselected)*: Needed prior to Phase 4 for live automated email notifications and guest checkout access copies.
  3. **WhatsApp Cloud API / OTP Provider Selection** *(Unselected)*: Needed prior to Phase 4 for live automated outbound WhatsApp alerts and `/orders/recover` one-time verification code delivery.
  4. **Merchant Bank Account Configuration Store** *(Unselected Operational Store)*: Owner decision in Phase 2/5 on where verified bank transfer details are stored outside source code for post-confirmation portal display.

---

## 6. Confirmation of Supporting Document Inspection & Synchronization

I confirm that **all five supporting architecture documents** were physically read, updated in place where needed, and verified synchronized with `/TIANAH_EMPIRE_ARCHITECTURE.md`:

- [x] `/docs/architecture.md` — inspected and synchronized (`§4.1`, `§5.2–§5.9`)
- [x] `/docs/database-schema.md` — inspected and synchronized (`§3.1`, `§3.3–§3.5`, `§4`)
- [x] `/docs/security-and-rls.md` — inspected and synchronized (`§1.1`, `§1.4`, `§4`)
- [x] `/docs/workflows-and-migrations.md` — inspected and synchronized (`§2–§4`, `§8–§9`)
- [x] `/docs/ai-coding-rules.md` — inspected and synchronized (`§1–§2`, `§5–§6`)

---

## 7. Distinction: Completed Documentation Corrections vs. Unimplemented Features & Unexecuted Tests

| Category | Status on Disk (`2026-12-10`) | Scope Clarification |
| :--- | :--- | :--- |
| **Phase 1 Architecture & Supporting Docs** (`TIANAH_EMPIRE_ARCHITECTURE.md`, `docs/*.md`, this report) | **Completed (Documentation Only)** | Reconciled for Decisions 1–4, `C-1`–`C-5`, and targeted corrections `C-7`–`C-10`. |
| **Workspace Placeholder Files** (`README.md`, minimal `package.json`, zero-dependency `server.mjs`) | **Existing Baseline Only** | Left untouched; `server.mjs` serves only a Phase 0 HTTP placeholder on port `3000`. |
| **Next.js App, TypeScript Domain, Zod Validators, API Routes & UI** (`src/*`, `vercel.json`, `.env.example`) | **NOT Implemented** | Blocked until formal Phase 1 owner approval (Phases 2–5). |
| **Supabase Schema, Triggers, RLS, Storage Buckets & RPC SQL** (`supabase/migrations/*`, `bootstrap_initial_admin()`) | **NOT Implemented / NOT Executed** | Illustrative SQL patterns in docs are specifications only; no SQL migrations have been authored or executed. |
| **Concurrency, Bootstrap Permission & Contact Acceptance Tests** (§10 of Master Spec & §5 of `ai-coding-rules.md`) | **NOT Yet Executed** | Specified as mandatory Phase 2/6 implementation acceptance gates; zero test suites exist or have run. |

---

## 8. Final Verification Checklist

- [x] **No application code, migrations, package installs, or runtime config files were created or modified.** (`README.md`, `package.json`, `server.mjs` untouched; zero `src/`, `supabase/`, `.env*`, or `vercel.json` files exist.)
- [x] **All confirmed business decisions and policies remain intact** (100% 24h thrift payment gate for delivery & pickup, separate custom payment policy, strict no-refund default, 24h exchange & separate misdescribed-item policies, post-confirmation bank details, active notification preference with no default, guest access & OTP recovery, NGN kobo, inches-only measurements).
- [x] **Multi-stock reservation concurrency strategy and `stock_quantity` semantics are unambiguous and consistent across all files (`C-7`).**
- [x] **5 concurrency acceptance scenarios are explicitly documented as planned/not yet executed (`C-7`).**
- [x] **Custom request and profile contact validation matches thrift order validation rules identically (`C-8`).**
- [x] **Initial admin bootstrap (`seyontovisode2@gmail.com`) explicitly revokes `EXECUTE` from `PUBLIC`, `anon`, and `authenticated`, and grants `EXECUTE` only to `service_role` (`C-9`).**
- [x] **Vercel + Supabase server-only isolation and unauthorized-caller bootstrap test requirements are documented (`C-9`).**
- [x] **All cross-document `Section 15` references were corrected to `Section 11` (`C-10`).**
- [x] **Master doc synchronization status accurately reflects that `docs/*.md` are synced for Phase 1 review (`C-10`).**
- [x] **All 5 supporting files under `docs/` were inspected and synchronized without copying/pasting the master file.**
- [x] **No remaining stale patterns (`Section 15`, `to be synced`, `agreement_access_tokens`, `uq_one_active_hold_per_product`, `foldername`, `cash_on_pickup`, `pos_on_pickup`) exist in active specifications.**
- [x] **Unselected providers (email, WhatsApp Cloud API/OTP) and merchant bank account store remain clearly flagged as open dependencies without invented choices.**
- [x] **Legal compliance review flag remains intact without inventing statutory exceptions.**
- [x] **Documentation corrections are strictly separated from unimplemented features and unexecuted tests.**
- [x] **Workspace historical review (`TIANAH_EMPIRE_PHASE_1_REVIEW.md`) and reconciliation report (`TIANAH_EMPIRE_PHASE_1_RECONCILIATION_REPORT.md`) remain preserved cleanly.**
- [x] **Phase 2 implementation remains explicitly blocked pending formal owner approval.**
- [x] **`TIANAH_EMPIRE_PHASE_1_CORRECTION_REPORT.md` exists cleanly at repository root with review date `2026-12-10`.**

---

## 9. Final Phase 1 Readiness Verdict

- **Verdict**: **`Ready for Formal Owner Approval`**
- All targeted findings (`C-7`, `C-8`, `C-9`, `C-10`) are fully resolved and verified consistent across `/TIANAH_EMPIRE_ARCHITECTURE.md` and all five supporting files in `/docs/`. Phase 2 implementation remains strictly **blocked** until formal Phase 1 owner sign-off.
