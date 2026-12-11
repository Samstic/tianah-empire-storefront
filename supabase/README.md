# TIANAH EMPIRE — Supabase Migration Workspace Guide (Phase 2 Step 4B.1)

> **Current Workspace State**: **Preparation Only — Zero SQL Migrations Created or Executed**  
> **Source Specification**: `PHASE_2_STEP_4A_DATABASE_MIGRATION_REVIEW_V7_1.md` (Owner Approved)  
> **Governance Docs**: `TIANAH_EMPIRE_ARCHITECTURE.md`, `docs/architecture.md`, `docs/database-schema.md`, `docs/security-and-rls.md`, `docs/workflows-and-migrations.md`, `docs/ai-coding-rules.md`

---

## 1. Purpose & Current Step Boundaries

This directory (`supabase/`) is the prepared Supabase CLI workspace for the independently owned TIANAH EMPIRE Supabase project.

At **Phase 2 Step 4B.1**:
- `supabase/config.toml` and `supabase/migrations/` are initialized cleanly.
- **Zero `.sql` migration files** have been written yet—implementation awaits independent review of this workspace preparation.
- **Zero SQL commands, `supabase db push`, `supabase migration up`, or remote Supabase mutations** have been run.
- **Zero secrets, credentials, project refs, or unresolved business settings** (`pattern-deliverables` max byte cap, initial category lists) have been placed or invented in config/docs.

---

## 2. Exact Eight-Migration Sequence & Dependencies (From V7.1 Section 8)

All database schema work must be authored as immutable, append-only files in `supabase/migrations/` using the exact order and dependency chain below (`YYYYMMDDHHMMSS` assigned sequentially when each file is authored):

| Order | Target Migration Filename | Depends On | Database Objects & Coupled Security Included |
| :---: | :--- | :--- | :--- |
| **01** | `YYYYMMDDHHMMSS_01_extensions_validators_profiles.sql` | Auth schema (`auth.users`) | `pgcrypto` extension (`extensions` schema); inch validators `[R1] is_valid_measurements_in()`, `[R2] is_valid_garment_measurements_in()`; trigger helper `[T1] set_updated_at()`; Table `[1] public.profiles`; role helpers `is_admin()`, `get_my_profile_role()`; triggers `[T2] handle_new_user()`, `[T3] prevent_role_escalation()` (`SECURITY INVOKER`), `[T4] validate_profile_contact_guard()` *(or attached once `custom_requests` exists—note `[T4]` references `custom_requests`, so check forward-ref timing when writing `01` vs `04`!)*; table grants, `ENABLE ROW LEVEL SECURITY`, and `profiles` policies. |
| **02** | `YYYYMMDDHHMMSS_02_catalog_measurements_enquiries.sql` | Migration `01` | Tables `[2] customer_measurements`, `[3] categories`, `resolve_product_sales_workflow()`, `[4] products`, `[5] product_images`, `[6] enquiries`, `[7] enquiry_items` (`sales_workflow_snapshot`, `'reversed'`, `converted_to_order_at`, `sale_reversed_*`, partial unique index `uq_one_confirmed_sale_per_one_of_one`); `[R3] get_public_product_availability()`; `[T1]` `updated_at` triggers; `products` column-level `UPDATE` revocations; `ENABLE ROW LEVEL SECURITY` + RLS policies for all 6 tables. |
| **03** | `YYYYMMDDHHMMSS_03_orders_reservations_guest_access.sql` | Migrations `01`, `02` | Tables `[8] orders` (`chk_orders_positive_listed_when_active`, `inventory_allocated`, `chk_orders_origin_enquiry`), deferred/cross-table `fk_enquiries_converted_order` and `products.confirmed_sale_*` foreign keys; `[9] order_items` (`item_status`, `sale_reversed_*`, `idx_order_items_order_active`), `[10] inventory_reservations` (`uq_one_active_hold_per_one_of_one`), `[11] order_access_tokens` (zero client privileges), `[12] order_recovery_challenges` (zero client privileges); `[T8] lock_inventory_reservation_lifecycle()`; `ENABLE ROW LEVEL SECURITY` + RLS policies for all 5 tables. |
| **04** | `YYYYMMDDHHMMSS_04_custom_requests_and_attachments.sql` | Migrations `01`, `02` | Tables `[13] custom_requests` (`chk_custom_service_deliverable`, `chk_custom_100pct_production_gate`) and `[14] custom_request_attachments`; `[T4] validate_profile_contact_guard()` attachment if deferred to post-`custom_requests`, `[T6] validate_custom_request_integrity()`, `[T7] validate_custom_attachment_ownership()`; `ENABLE ROW LEVEL SECURITY` + RLS policies for both tables. |
| **05** | `YYYYMMDDHHMMSS_05_agreements_and_schedules.sql` | Migrations `03`, `04` | Tables `[15] agreements`, `[16] agreement_versions`, deferred `fk_agreements_current_version_same_agreement`, and `[17] payment_schedule_items`; immutability triggers `[T9] enforce_agreement_version_immutability()` & `[T10] enforce_payment_schedule_immutability()`; deferred commit guard `[T17] verify_payment_schedule_on_commit()`; `ENABLE ROW LEVEL SECURITY` + RLS policies for all 3 tables. |
| **06** | `YYYYMMDDHHMMSS_06_payments_deliveries_returns_logs.sql` | Migrations `03`, `04`, `05` | Tables `[18] payments`, `[19] deliveries` (with V7.1 `'cancelled'` status), `[20] thrift_return_requests` (`chk_returns_category_type_matrix`, `chk_returns_24h_eligibility`, `chk_returns_decision_resolution_rules`), `[21] thrift_return_evidence`, `[22] communication_logs`, `[23] notification_logs`, `[24] admin_notifications`, `[25] admin_audit_logs`; triggers `[T5] protect_derived_financial_and_decision_columns()`, `[T11] validate_payment_integrity()`, `[T12] validate_delivery_integrity()`, `[T13] validate_thrift_return_integrity()`, `[T14] sync_thrift_return_evidence_count()`, `[T15] verify_return_evidence_on_commit()`, `[T16] enforce_admin_audit_immutability()`; `ENABLE ROW LEVEL SECURITY` + RLS policies for all 8 tables. |
| **07** | `YYYYMMDDHHMMSS_07_storage_buckets_and_policies.sql` | Migrations `01`, `06` *(+ Owner Decision **B1**)* | Creates all 5 Storage buckets (`product-media` public + `custom-references`, `payment-proofs`, `return-evidence`, `pattern-deliverables` private) and `product-media` `storage.objects` policies. **Blocked until owner confirms `B1` (`pattern-deliverables` `file_size_limit`).** |
| **08** | `YYYYMMDDHHMMSS_08_atomic_rpcs_and_bootstrap.sql` | Migrations `01`–`06` | All public & internal PostgreSQL functions `[R4]`–`[R23B]` (including `[R4] bootstrap_initial_admin()`, `[R5] grant_admin_role()`, `_sweep_expired_reservations_locked`, `_create_whatsapp_enquiry_core`, `[R8A]`, V7.1 hardened `[R8B] record_enquiry_outcome()`, `[R9-INTERNAL] _reverse_order_impact_for_item_locked()`, `[R9]`, `[R9C]`, `[R9B]`, `[R10*]`, `[R11]`, `[R12]`, `[R13]`–`[R15]`, `[R16*]`–`[R19]` with V7.1 separated `reverse_payment()`, `[R20]`–`[R23B]`) + strict `REVOKE`/`GRANT` statements. |

### Optional / Post-Schema Seed File (Non-Blocking)
- `supabase/seed.sql` *(deferred, `[db.seed].enabled = false` in `config.toml`)*: Structural catalog categories only once owner confirms V7.1 Section **11.2** (`S1`–`S2`), keeping `'whatsapp_enquiry'` as the strict default and containing zero fake products, test users, or plaintext secrets.

> **Implementation Cross-Dependency Note for Migration 01 vs. 04 & 03 vs. 06**:
> During Migration `01` authoring, check two forward references from V7.1:
> 1. `[T4] validate_profile_contact_guard()` queries `public.custom_requests` (created in Migration `04`). Author `[T4]` and its `profiles` trigger in Migration `04` (after `CREATE TABLE public.custom_requests`) so Migration `01` executes cleanly in isolation even before `04` runs!
> 2. Similarly, `[T5] protect_derived_financial_and_decision_columns()` attaches triggers to `orders`, `custom_requests`, `agreements`, `agreement_versions`, `payments`, and `thrift_return_requests` (all present by Migration `06`). Keeping `[T5]` in Migration `06` guarantees Migrations `01`–`05` execute cleanly step by step with zero missing-relation errors.

---

## 3. Impact of the Unresolved `pattern-deliverables` Max File-Size Decision (`B1`)

Per V7.1 Section 11.1 (`B1`), `pattern-deliverables` has `file_size_limit = NULL /* <OWNER_APPROVED_PATTERN_MAX_BYTES> */`:
- **Blocked Migration**: **ONLY Migration `07` (`YYYYMMDDHHMMSS_07_storage_buckets_and_policies.sql`)** depends directly on `<OWNER_APPROVED_PATTERN_MAX_BYTES>` (the `INSERT INTO storage.buckets` row for `'pattern-deliverables'`).
- **Unblocked Migrations**: **Migrations `01` through `06` and `08`** contain zero `storage.buckets` DDL and zero dependencies on `pattern-deliverables` `file_size_limit` (Migration `06` validates path prefixes only inside `[T12]`, and `[R4]`–`[R23B]` in Migration `08` do not depend on `storage.buckets` rows).
- **Rule**: Never invent or hardcode a `pattern-deliverables` byte cap prior to explicit owner confirmation.

---

## 4. Secret Protection & Independent Supabase Workflow

1. **Protected Files & Variables**:
   - `.gitignore` explicitly excludes `.env`, `.env*.local`, `.env.local.`, `supabase/.temp/`, and `supabase/.branches/` while allowing `!.env.example`.
   - `src/lib/supabase/env.ts` and `client.ts` / `server.ts` consume only `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`.
   - `src/lib/supabase/admin.ts` is guarded by `import "server-only";` and reads `SUPABASE_SECRET_KEY` strictly on the server with `autoRefreshToken: false` and `persistSession: false`.
   - Never expose `SUPABASE_SECRET_KEY`, `SUPABASE_ACCESS_TOKEN`, `SUPABASE_DB_PASSWORD`, `CRON_SECRET`, or `GUEST_SESSION_SECRET` in `supabase/config.toml`, `supabase/migrations/*.sql`, `supabase/seed.sql`, or Git commits.
2. **Compatibility with Independently Controlled Supabase**:
   - `supabase/config.toml` uses project-neutral settings (`project_id = "tianah-empire-storefront"`) with zero vendor lock-in or hardcoded project refs.
   - Because this container environment currently has **no `.git` directory, no Docker daemon, and no pre-installed `supabase` CLI**, remote linking (`supabase link --project-ref <STAGING_REF>`), local Docker resets, or pushing must run only from the owner's controlled workstation / CI runner using short-lived authenticated CLI sessions or scoped CI secrets—never from container AI execution without explicit approval.

---

## 5. Isolated Staging Review & Verification Protocol (Before Production)

Every migration increment will follow this gated sequence against an **isolated staging Supabase project** (never directly against production):

1. **Author & Static Review**: Draft Migrations `01`–`08` locally from `PHASE_2_STEP_4A_DATABASE_MIGRATION_REVIEW_V7_1.md`; inspect diffs and verify coupled `ENABLE ROW LEVEL SECURITY`, `REVOKE`/`GRANT`, and `search_path = pg_catalog, public` before any DB command runs.
2. **Isolated Staging Dry-Run & Apply**:
   - Link **only** to the isolated staging project (`supabase link --project-ref <STAGING_PROJECT_REF>`) or run against a local Docker PostgreSQL (`supabase start` / `supabase db reset`).
   - Run `supabase db push --dry-run --linked` against staging, review the exact migration plan, then apply migrations `01`–`06` & `08` (and `07` once owner confirms `B1`).
3. **Execute V7.1 SQL Verification Suite (`Tests 1–22`)**:
   - Run Section 10.1 (`BEGIN; ... ROLLBACK;`) in staging/test SQL console/psql so zero test fixtures persist. Confirm all 22 security, RLS, role-escalation, reservation, agreement-schedule, refund/reversal separation, and `record_enquiry_outcome()` whitelist assertions pass.
4. **Execute Multi-Session Concurrency Tests (V7.1 Section 10.2)**:
   - Run parallel connection tests (e.g., `Vitest` + `pg` workers against isolated staging) covering hold vs. enquiry races, dual-admin sale confirmation, agreement confirmation vs. revision locks, cron expiry sweep vs. `verify_payment()`, and converted-order reversal vs. payment claims (`0` deadlocks `40P01`).
5. **Type Generation & Application Compile Check**:
   - Run `supabase gen types typescript --linked > src/types/database.ts` (targeting staging, matching schema).
   - Run `npm run typecheck && npm run lint && npm run build`.
6. **Production Gate**:
   - Only after staging verification passes, owner approves `B1` (for Migration `07`), and PR review merges on GitHub `main`, link to the production Supabase project, run `supabase db push --dry-run --linked`, apply migrations, verify zero schema drift (`supabase db diff --linked`), and follow up with protected one-time `bootstrap_initial_admin()` once `seyontovisode2@gmail.com` confirms email.
