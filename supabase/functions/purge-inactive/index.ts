// Nudge · Edge Function "purge-inactive": borra las cuentas que no se usaron
// en el plazo que cada persona eligió (1, 3 o 6 meses). La llama una vez al
// día pg_cron (ver 20261210_inactivity_deletion.sql).
//
// Usa el secreto PUSH_WEBHOOK_SECRET que ya existe para la función push.
// Desplegar con verificación de JWT desactivada (la protege x-purge-secret):
//   supabase functions deploy purge-inactive --no-verify-jwt

import { createClient } from "npm:@supabase/supabase-js@2";
import { purgeAccount, sameSecret } from "../_shared/purge.ts";

const SECRET = Deno.env.get("PUSH_WEBHOOK_SECRET")!;
const supabase = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
);

Deno.serve(async (req) => {
  if (req.method !== "POST" || !sameSecret(req.headers.get("x-purge-secret"), SECRET)) {
    return new Response("forbidden", { status: 403 });
  }
  const { data, error } = await supabase.rpc("inactive_accounts");
  if (error) return new Response(error.message, { status: 500 });

  let deleted = 0;
  for (const userId of (data ?? []) as string[]) {
    try {
      await purgeAccount(supabase, userId);
      deleted++;
    } catch (e) {
      // Sin datos de la persona en el registro: solo el error.
      console.error("purge failed", e instanceof Error ? e.message : e);
    }
  }
  return new Response(JSON.stringify({ deleted }), { headers: { "Content-Type": "application/json" } });
});
