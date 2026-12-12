# TIANAH EMPIRE — Supabase Migration Workspace Guide (Phase 2 Step 4B.2)

> **Current Workspace State**: **8 Migrations, Seed Template & Verification Suite Authored — NOT EXECUTED**  
> **Source Specification**: `PHASE_2_STEP_4A_DATABASE_MIGRATION_REVIEW_V7_1.md` (Owner Approved + Step 4B.2 Targeted SQL Corrections)  
> **Governance Docs**: `TIANAH_EMPIRE_ARCHITECTURE.md`, `docs/architecture.md`, `docs/database-schema.md`, `docs/security-and-rls.md`, `docs/workflows-and-migrations.md`, `docs/ai-coding-rules.md`

---

## 1. Purpose & Current Step Status

This directory (`supabase/`) is the Supabase CLI migration workspace for the independently owned TIANAH EMPIRE Supabase project.

At **Phase 2 Step 4B.2**:
- **All 8 sequential `.sql` migration files** (`20261212000100_01_...sql` through `20261212000800_08_...sql`) are authored in `supabase/migrations/`.
- **`supabase/seed.sql`** exists as a non-destructive no-op template awaiting owner catalog decisions `S1`–`S2` (`[db.seed].enabled = false` in `supabase/config.toml`).
- **`supabase/tests/v7_1_verification_suite.sql`** (`Tests 1–25` wrapped in `BEGIN; ... ROLLBACK;`) exists outside `supabase/migrations/` for isolated local/staging verification.
- **Zero SQL commands have been executed**, **zero remote Supabase changes have been made**, and **staging execution is still awaiting owner review and approval**.
- **Zero secrets, credentials, project refs, or invented catalog rows** exist anywhere in `supabase/`.

---

## 2. Exact Eight-Migration Sequence & Dependencies (From V7.1 Section 8)

All database schema files in `supabase/migrations/` follow this strict ascending dependency order:

| Order | Migration Filename | Depends On | Database Objects & Coupled Security Included |
| :---: | :--- | :--- | :--- |
| **01** | `20261212000100_01_extensions_validators_profiles.sql` | Auth schema (`auth.users`) | Schema/function default privilege hardening; `pgcrypto` (`extensions`); inch validators `[R1] is_valid_measurements_in()`, `[R2] is_valid_garment_measurements_in()` (with explicit `EXECUTE` grants for `CHECK` constraints); `[T1] set_updated_at()`; Table `[1] public.profiles`; role helpers `is_admin()`, `get_my_profile_role()`; triggers `[T2] handle_new_user()`, `[T3] prevent_role_escalation()` (`SECURITY INVOKER`); table/column grants, `ENABLE ROW LEVEL SECURITY`, and `profiles` policies. |
| **02** | `20261212000200_02_catalog_measurements_enquiries.sql` | Migration `01` | Tables `[2] customer_measurements`, `[3] categories`, `resolve_product_sales_workflow()`, `[4] products`, `[5] product_images`, `[6] enquiries`, `[7] enquiry_items` (`sales_workflow_snapshot`, `'reversed'`, `converted_to_order_at`, `sale_reversed_*`, partial unique index `uq_one_confirmed_sale_per_one_of_one`); `[T1]` triggers; `products` column-level `UPDATE` revocations; `ENABLE ROW LEVEL SECURITY` + RLS policies for all 6 tables. |
| **03** | `20261212000300_03_orders_reservations_guest_access.sql` | Migrations `01`, `02` | Tables `[8] orders` (`chk_orders_positive_listed_when_active`, `inventory_allocated`, `chk_orders_origin_enquiry`), cross-table `fk_enquiries_converted_order` and `products.confirmed_sale_*` FKs; `[9] order_items`, `[10] inventory_reservations` (`uq_one_active_hold_per_one_of_one`), `[T8] lock_inventory_reservation_lifecycle()`, `[R3] get_public_product_availability()` *(placed after `inventory_reservations` with standard PostgreSQL `GREATEST(...)`)*; `[11] order_access_tokens` & `[12] order_recovery_challenges` (default-deny); `ENABLE ROW LEVEL SECURITY` + policies for all 5 tables. |
| **04** | `20261212000400_04_custom_requests_and_attachments.sql` | Migrations `01`, `02` | Tables `[13] custom_requests` (`chk_custom_service_deliverable`, `chk_custom_100pct_production_gate`) and `[14] custom_request_attachments`; `[T4] validate_profile_contact_guard()` *(attached here after `custom_requests` exists)*, `[T6] validate_custom_request_integrity()`, `[T7] validate_custom_attachment_ownership()`; `ENABLE ROW LEVEL SECURITY` + policies for both tables. |
| **05** | `20261212000500_05_agreements_and_schedules.sql` | Migrations `03`, `04` | Tables `[15] agreements`, `[16] agreement_versions`, deferred `fk_agreements_current_version_same_agreement`, `[17] payment_schedule_items`; immutability triggers `[T9]` & `[T10]`; deferred commit guard `[T17] verify_payment_schedule_on_commit()`; `ENABLE ROW LEVEL SECURITY` + policies for all 3 tables. |
| **06** | `20261212000600_06_payments_deliveries_returns_logs.sql` | Migrations `03`, `04`, `05` | Tables `[18] payments`, `[19] deliveries` (with `'cancelled'` status), `[20] thrift_return_requests`, `[21] thrift_return_evidence`, `[22] communication_logs`, `[23] notification_logs`, `[24] admin_notifications`, `[25] admin_audit_logs`; triggers `[T5] protect_derived_financial_and_decision_columns()` *(all 7 attachments)*, `[T11]`–`[T16]`; `ENABLE ROW LEVEL SECURITY` + policies for all 8 tables. |
| **07** | `20261212000700_07_storage_buckets_and_policies.sql` | Migrations `01`, `06` | Upserts (`ON CONFLICT (id) DO UPDATE`) all 5 Storage buckets (`product-media` public 5 MiB; `custom-references`, `payment-proofs`, `return-evidence` private 5 MiB; `pattern-deliverables` private **`52428800` bytes / 50 MiB**), creates repeatable `product-media` `storage.objects` policies, defines `service_role`-restricted `public.verify_storage_buckets_and_policies()`, and invokes it post-upsert to verify bucket settings, policy integrity, and private-bucket isolation. |
| **08** | `20261212000800_08_atomic_rpcs_and_bootstrap.sql` | Migrations `01`–`06` | All public & internal functions `[R4]`–`[R23B]` (including `[R4] bootstrap_initial_admin()`, `[R5] grant_admin_role()`, `_sweep_expired_reservations_locked`, `_create_whatsapp_enquiry_core`, `[R8A]`, `[R8B] record_enquiry_outcome()`, `[R9-INTERNAL]`, `[R9]`, `[R9C]`, `[R9B]`, `[R10*]`, `[R11]`–`[R19]` with separated `reverse_payment()`, `[R20]`–`[R23B]`) + strict `REVOKE`/`GRANT` statements. |

### Optional / Post-Schema Seed File (`supabase/seed.sql`)
- `supabase/seed.sql` currently contains only a non-destructive `SELECT 1;` placeholder (`[db.seed].enabled = false` in `config.toml`), pending owner sign-off on V7.1 Section **11.2** (`S1`–`S2`).

---

## 3. Storage Decision (`B1`) & Bootstrap Review Status

- **Decision `B1` (`pattern-deliverables` Cap) — Resolved**: Owner approved **`52428800` bytes (50 MiB)** with private access (`public = false`). Migration `07` applies this limit via `ON CONFLICT (id) DO UPDATE` plus post-upsert checks so existing conflicting buckets cannot silently retain weaker settings.
- **Initial Administrator Bootstrap (`bootstrap_initial_admin()`) — Owner-Approved Option A**: Retains verified owner-email identification inside Migration `08` with `service_role`-only `EXECUTE` grants, `pg_advisory_xact_lock`, normalized email matching, ambiguous-match/banned/deleted/unverified rejections, `uq_admin_audit_logs_single_bootstrap` one-time unique index, and PII-free audit logging.

---

## 4. Secret Protection & Independent Supabase Workflow

1. **Protected Files & Variables**:
   - `.gitignore` excludes `.env`, `.env*.local`, `.env.local.`, `supabase/.temp/`, and `supabase/.branches/` while allowing `!.env.example`.
   - `src/lib/supabase/env.ts`, `client.ts`, and `server.ts` consume only `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`.
   - `src/lib/supabase/admin.ts` is guarded by `import "server-only";` and reads `SUPABASE_SECRET_KEY` strictly on the server.
   - Never place `SUPABASE_SECRET_KEY`, `SUPABASE_ACCESS_TOKEN`, `SUPABASE_DB_PASSWORD`, `CRON_SECRET`, or `GUEST_SESSION_SECRET` in `supabase/config.toml`, `supabase/migrations/*.sql`, `supabase/seed.sql`, or Git commits.
2. **Pre-Execution Staging Checks**:
   - Compare `major_version` in `supabase/config.toml` against your actual Supabase staging database PostgreSQL version before running CLI commands.
   - Because this container environment has no Docker daemon or pre-installed `supabase` CLI, execute linking (`supabase link --project-ref <STAGING_REF>`), dry-runs, and pushes only from an owner-controlled workstation or CI runner after approval.

---

## 5. Isolated Staging Review & Verification Protocol (Awaiting Approval)

Every migration increment must follow this gated sequence against an **isolated staging Supabase project** (never directly against production):

1. **Owner Review & Sign-Off**: Review Migrations `01`–`08` and confirm PostgreSQL `major_version` parity against your Supabase staging database.
2. **Isolated Staging Dry-Run & Apply**:
   - Link **only** to the isolated staging project (`supabase link --project-ref <STAGING_PROJECT_REF>`) or run against local Docker PostgreSQL (`supabase start` / `supabase db reset`).
   - Run `supabase db push --dry-run --linked` against staging, review the plan, and apply Migrations `01`–`08`.
3. **Execute V7.1 SQL Verification Suite (`supabase/tests/v7_1_verification_suite.sql` — `Tests 1–25`)**:
   - Run inside `BEGIN; ... ROLLBACK;` against the staging/test database so zero test fixtures persist. Confirm all 25 tests pass (including `[R3] get_public_product_availability()`, Migration `07` Storage bucket conflict/remediation checks, and `[R4] bootstrap_initial_admin()` privilege/verification/one-time security assertions).
4. **Execute Multi-Session Concurrency Tests (V7.1 Section 10.2)**:
   - Run parallel connection tests covering hold vs. enquiry races, dual-admin sale confirmation, agreement confirmation vs. revision locks, cron expiry sweep vs. `verify_payment()`, and converted-order reversal vs. payment claims (`0` deadlocks `40P01`).
5. **Type Generation & Application Compile Check**:
   - Run `supabase gen types typescript --linked > src/types/database.ts` (targeting staging).
   - Run `npm run typecheck && npm run lint && npm run build`.
6. **Production Gate**:
   - Only after staging verification passes and PR review merges to `main`, link to production, run `supabase db push --dry-run --linked`, apply Migrations `01`–`08`, verify zero schema drift (`supabase db diff --linked`), and execute protected one-time `bootstrap_initial_admin()`.
