// Nudge · Edge Function "purge-inactive": borra las cuentas que no se usaron
// en el plazo que cada persona eligió (1, 3 o 6 meses). La llama una vez al
// día pg_cron (ver 20261210_inactivity_deletion.sql).
//
// Usa el secreto PUSH_WEBHOOK_SECRET que ya existe para la función push.
// Desplegar con verificación de JWT desactivada (la protege x-purge-secret):
//   supabase functions deploy purge-inactive --no-verify-jwt

import { createClient } from "npm:@supabase/supabase-js@2";

const SECRET = Deno.env.get("PUSH_WEBHOOK_SECRET")!;
const supabase = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
);

function sameSecret(a: string | null, b: string): boolean {
  if (a === null || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

async function purge(userId: string): Promise<void> {
  // 1. Archivos cifrados pendientes, enviados o recibidos.
  const { data: files, error: filesError } = await supabase.rpc("inactive_account_files", { p_user: userId });
  if (filesError) throw filesError;
  const names = (files ?? []) as string[];
  for (let i = 0; i < names.length; i += 100) {
    const { error } = await supabase.storage.from("encrypted-drawings").remove(names.slice(i, i + 100));
    if (error) throw error;
  }
  // 2. Filas en las tablas de la app.
  const { error: rowsError } = await supabase.rpc("purge_account_rows", { p_user: userId });
  if (rowsError) throw rowsError;
  // 3. La cuenta (llaves de Signal, tokens push y actividad se van en cascada).
  const { error } = await supabase.auth.admin.deleteUser(userId);
  if (error) throw error;
}

Deno.serve(async (req) => {
  if (req.method !== "POST" || !sameSecret(req.headers.get("x-purge-secret"), SECRET)) {
    return new Response("forbidden", { status: 403 });
  }
  const { data, error } = await supabase.rpc("inactive_accounts");
  if (error) return new Response(error.message, { status: 500 });

  let deleted = 0;
  for (const userId of (data ?? []) as string[]) {
    try {
      await purge(userId);
      deleted++;
    } catch (e) {
      // Sin datos de la persona en el registro: solo el error.
      console.error("purge failed", e instanceof Error ? e.message : e);
    }
  }
  return new Response(JSON.stringify({ deleted }), { headers: { "Content-Type": "application/json" } });
});
