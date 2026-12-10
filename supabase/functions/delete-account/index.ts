// Nudge · Edge Function "delete-account": la persona borra su propia cuenta.
//
// Con verificación en dos pasos activa, exige una sesión con el código (aal2):
// la contraseña robada sola no basta para borrar la cuenta. Y un dispositivo
// agregado hace menos de 24 h tampoco puede.
// Desplegar con verificación de JWT activada (la normal):
//   supabase functions deploy delete-account

import { createClient } from "npm:@supabase/supabase-js@2";
import { jwtClaims, purgeAccount } from "../_shared/purge.ts";

const admin = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
);

function reply(status: number, error?: string): Response {
  return new Response(JSON.stringify(error ? { error } : { ok: true }), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return reply(405, "method_not_allowed");
  const jwt = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: { user }, error } = await admin.auth.getUser(jwt);
  if (error || !user) return reply(401, "not_authenticated");

  const claims = jwtClaims(jwt);
  const verified = (user.factors ?? []).some((f) => f.status === "verified");
  if (verified && claims.aal !== "aal2") return reply(403, "mfa_required");

  // Un dispositivo recién agregado espera 24 h antes de poder borrar la cuenta.
  const { data: device } = await admin.from("devices")
    .select("trusted_at, removed_at")
    .eq("user_id", user.id)
    .eq("session_id", String(claims.session_id ?? ""))
    .maybeSingle();
  if (!device || device.removed_at) return reply(403, "device_not_registered");
  if (new Date(device.trusted_at).getTime() > Date.now()) return reply(403, "device_not_trusted_yet");

  try {
    await purgeAccount(admin, user.id);
  } catch (e) {
    console.error("delete-account failed", e instanceof Error ? e.message : e);
    return reply(500, "delete_failed");
  }
  return reply(200);
});
