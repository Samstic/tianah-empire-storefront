import "server-only";

import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import { getSupabasePublicEnv } from "./env";

const serviceRoleKeySchema = z
  .string()
  .trim()
  .min(1, "SUPABASE_SERVICE_ROLE_KEY must be set.");

export function createSupabaseAdminClient(): SupabaseClient {
  const { url } = getSupabasePublicEnv();
  const parsedKey = serviceRoleKeySchema.safeParse(
    process.env.SUPABASE_SERVICE_ROLE_KEY
  );

  if (!parsedKey.success) {
    throw new Error(
      `Supabase server-only service configuration is invalid or missing: ${parsedKey.error.issues
        .map((issue) => issue.message)
        .join(" ")}`
    );
  }

  return createClient(url, parsedKey.data, {
    auth: {
      autoRefreshToken: false,
      persistSession: false,
    },
  });
}
