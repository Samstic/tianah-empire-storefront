import "server-only";

import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import { z } from "zod";
import { getSupabasePublicUrl } from "./env";

const secretKeySchema = z
  .string()
  .trim()
  .min(1, "SUPABASE_SECRET_KEY must be set.");

export function createSupabaseAdminClient(): SupabaseClient {
  const url = getSupabasePublicUrl();
  const parsedKey = secretKeySchema.safeParse(process.env.SUPABASE_SECRET_KEY);

  if (!parsedKey.success) {
    throw new Error(
      `Supabase server-only secret key configuration is invalid or missing: ${parsedKey.error.issues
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
