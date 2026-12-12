-- =============================================================================
-- TIANAH EMPIRE — Migration 07: Storage Buckets & Storage Policies
-- Authoritative Spec: PHASE_2_STEP_4A_DATABASE_MIGRATION_REVIEW_V7_1.md (Section 7)
-- Owner-Approved Limit (Decision B1): pattern-deliverables = 52428800 bytes (50 MiB), private
-- Depends On: Migrations 01, 06
-- Status: Authored SQL — NOT EXECUTED
-- =============================================================================

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES
  ('product-media', 'product-media', true, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
  ('custom-references', 'custom-references', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
  ('payment-proofs', 'payment-proofs', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf']),
  ('return-evidence', 'return-evidence', false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']),
  ('pattern-deliverables', 'pattern-deliverables', false, 52428800, ARRAY['application/pdf', 'image/png', 'image/jpeg', 'application/zip'])
ON CONFLICT (id) DO UPDATE
SET
  name = EXCLUDED.name,
  public = EXCLUDED.public,
  file_size_limit = EXCLUDED.file_size_limit,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

-- Public catalog media policies (idempotent; 4 private buckets intentionally have zero direct anon/authenticated policies)
DROP POLICY IF EXISTS product_media_public_read ON storage.objects;
CREATE POLICY product_media_public_read ON storage.objects FOR SELECT TO public
  USING (bucket_id = 'product-media');

DROP POLICY IF EXISTS product_media_admin_insert ON storage.objects;
CREATE POLICY product_media_admin_insert ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'product-media' AND public.is_admin());

DROP POLICY IF EXISTS product_media_admin_update ON storage.objects;
CREATE POLICY product_media_admin_update ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'product-media' AND public.is_admin())
  WITH CHECK (bucket_id = 'product-media' AND public.is_admin());

DROP POLICY IF EXISTS product_media_admin_delete ON storage.objects;
CREATE POLICY product_media_admin_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'product-media' AND public.is_admin());

-- Reusable post-upsert verification function: ensures existing buckets can never silently retain
-- incompatible settings and private buckets retain zero direct storage.objects policies.
CREATE OR REPLACE FUNCTION public.verify_storage_buckets_and_policies()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, storage
AS $$
DECLARE
  v_jwt_role text := NULLIF(
    COALESCE(
      NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), ''),
      NULLIF(pg_catalog.current_setting('request.jwt.claims', true), '')::jsonb ->> 'role'
    ),
    ''
  );
  v_expected record;
  v_actual record;
  v_dup_name_cnt integer;
  v_bad_policy_cnt integer;
  v_public_policy_cnt integer;
  v_unexpected_product_policy_cnt integer;
  v_storage_rls boolean;
BEGIN
  IF NOT (
    v_jwt_role = 'service_role'
    OR (v_jwt_role IS NULL AND session_user IN ('postgres', 'supabase_admin'))
  ) THEN
    RAISE EXCEPTION 'verify_storage_buckets_and_policies() requires service_role.'
      USING ERRCODE = '42501';
  END IF;

  SELECT c.relrowsecurity
  INTO v_storage_rls
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'storage'
    AND c.relname = 'objects';

  IF v_storage_rls IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'RLS must remain enabled on storage.objects.'
      USING ERRCODE = 'P0001';
  END IF;

  FOR v_expected IN
    SELECT *
    FROM (
      VALUES
        ('product-media'::text, true, 5242880::bigint, ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]),
        ('custom-references'::text, false, 5242880::bigint, ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]),
        ('payment-proofs'::text, false, 5242880::bigint, ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf']::text[]),
        ('return-evidence'::text, false, 5242880::bigint, ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]),
        ('pattern-deliverables'::text, false, 52428800::bigint, ARRAY['application/pdf', 'image/png', 'image/jpeg', 'application/zip']::text[])
    ) AS t(id, req_public, req_limit, req_mimes)
  LOOP
    SELECT id, name, public, file_size_limit, allowed_mime_types
    INTO v_actual
    FROM storage.buckets
    WHERE id = v_expected.id;

    IF v_actual.id IS NULL
       OR v_actual.name IS DISTINCT FROM v_expected.id
       OR v_actual.public IS DISTINCT FROM v_expected.req_public
       OR v_actual.file_size_limit IS DISTINCT FROM v_expected.req_limit
       OR v_actual.allowed_mime_types IS DISTINCT FROM v_expected.req_mimes THEN
      RAISE EXCEPTION 'Storage bucket % has missing or incompatible configuration (public=%, limit=%, mimes=%).',
        v_expected.id, v_actual.public, v_actual.file_size_limit, v_actual.allowed_mime_types
        USING ERRCODE = 'P0001';
    END IF;
  END LOOP;

  SELECT pg_catalog.count(*)::integer
  INTO v_dup_name_cnt
  FROM storage.buckets
  WHERE name IN ('product-media', 'custom-references', 'payment-proofs', 'return-evidence', 'pattern-deliverables')
    AND id IS DISTINCT FROM name;

  IF v_dup_name_cnt > 0 THEN
    RAISE EXCEPTION 'Conflicting storage.buckets row detected with mismatched id/name.'
      USING ERRCODE = 'P0001';
  END IF;

  SELECT pg_catalog.count(*)::integer
  INTO v_bad_policy_cnt
  FROM pg_catalog.pg_policies
  WHERE schemaname = 'storage'
    AND tablename = 'objects'
    AND (
      qual ILIKE '%custom-references%' OR with_check ILIKE '%custom-references%'
      OR qual ILIKE '%payment-proofs%' OR with_check ILIKE '%payment-proofs%'
      OR qual ILIKE '%return-evidence%' OR with_check ILIKE '%return-evidence%'
      OR qual ILIKE '%pattern-deliverables%' OR with_check ILIKE '%pattern-deliverables%'
    );

  IF v_bad_policy_cnt > 0 THEN
    RAISE EXCEPTION 'Unexpected direct storage.objects policy detected on private buckets.'
      USING ERRCODE = 'P0001';
  END IF;

  SELECT pg_catalog.count(*)::integer
  INTO v_public_policy_cnt
  FROM pg_catalog.pg_policies
  WHERE schemaname = 'storage'
    AND tablename = 'objects'
    AND (
      (policyname = 'product_media_public_read' AND cmd = 'SELECT' AND qual ILIKE '%product-media%')
      OR (policyname = 'product_media_admin_insert' AND cmd = 'INSERT' AND with_check ILIKE '%product-media%' AND with_check ILIKE '%is_admin()%')
      OR (policyname = 'product_media_admin_update' AND cmd = 'UPDATE' AND qual ILIKE '%product-media%' AND qual ILIKE '%is_admin()%' AND with_check ILIKE '%product-media%' AND with_check ILIKE '%is_admin()%')
      OR (policyname = 'product_media_admin_delete' AND cmd = 'DELETE' AND qual ILIKE '%product-media%' AND qual ILIKE '%is_admin()%')
    );

  IF v_public_policy_cnt <> 4 THEN
    RAISE EXCEPTION 'Missing or altered product-media storage.objects policies (expected 4, found %).', v_public_policy_cnt
      USING ERRCODE = 'P0001';
  END IF;

  SELECT pg_catalog.count(*)::integer
  INTO v_unexpected_product_policy_cnt
  FROM pg_catalog.pg_policies
  WHERE schemaname = 'storage'
    AND tablename = 'objects'
    AND (qual ILIKE '%product-media%' OR with_check ILIKE '%product-media%')
    AND policyname NOT IN (
      'product_media_public_read',
      'product_media_admin_insert',
      'product_media_admin_update',
      'product_media_admin_delete'
    );

  IF v_unexpected_product_policy_cnt > 0 THEN
    RAISE EXCEPTION 'Unexpected extra storage.objects policy detected for product-media.'
      USING ERRCODE = 'P0001';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.verify_storage_buckets_and_policies() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.verify_storage_buckets_and_policies() TO service_role;

DO $$
BEGIN
  PERFORM public.verify_storage_buckets_and_policies();
END $$;
