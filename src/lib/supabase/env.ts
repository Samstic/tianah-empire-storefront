import { z } from "zod";

const supabaseUrlSchema = z
  .string()
  .trim()
  .url("NEXT_PUBLIC_SUPABASE_URL must be a valid URL.");

const supabasePublicEnvSchema = z.object({
  url: supabaseUrlSchema,
  publishableKey: z
    .string()
    .trim()
    .min(1, "NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY must be set."),
});

export interface SupabasePublicEnv {
  url: string;
  publishableKey: string;
}

export function getSupabasePublicUrl(): string {
  const parsed = supabaseUrlSchema.safeParse(
    process.env.NEXT_PUBLIC_SUPABASE_URL
  );

  if (!parsed.success) {
    throw new Error(
      `Supabase URL configuration is invalid or missing: ${parsed.error.issues
        .map((issue) => issue.message)
        .join(" ")}`
    );
  }

  return parsed.data;
}

export function getSupabasePublicEnv(): SupabasePublicEnv {
  const parsed = supabasePublicEnvSchema.safeParse({
    url: process.env.NEXT_PUBLIC_SUPABASE_URL,
    publishableKey: process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY,
  });

  if (!parsed.success) {
    throw new Error(
      `Supabase public configuration is invalid or missing: ${parsed.error.issues
        .map((issue) => issue.message)
        .join(" ")}`
    );
  }

  return parsed.data;
}
