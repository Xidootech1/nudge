// Borrado completo de una cuenta: archivos cifrados pendientes, filas de la
// app y el usuario de Auth. Lo usan delete-account y purge-inactive.
import type { SupabaseClient } from "npm:@supabase/supabase-js@2";

export async function purgeAccount(admin: SupabaseClient, userId: string): Promise<void> {
  // 1. Archivos cifrados pendientes, enviados o recibidos.
  const { data: files, error: filesError } = await admin.rpc("inactive_account_files", { p_user: userId });
  if (filesError) throw filesError;
  const names = (files ?? []) as string[];
  for (let i = 0; i < names.length; i += 100) {
    const { error } = await admin.storage.from("encrypted-drawings").remove(names.slice(i, i + 100));
    if (error) throw error;
  }
  // 2. Filas en las tablas de la app.
  const { error: rowsError } = await admin.rpc("purge_account_rows", { p_user: userId });
  if (rowsError) throw rowsError;
  // 3. La cuenta (llaves de Signal, tokens push y actividad se van en cascada).
  const { error } = await admin.auth.admin.deleteUser(userId);
  if (error) throw error;
}

export function sameSecret(a: string | null, b: string): boolean {
  if (a === null || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

/// Lee los datos del JWT (ya verificado con auth.getUser).
export function jwtClaims(jwt: string): Record<string, unknown> {
  const part = jwt.split(".")[1] ?? "";
  const json = atob(part.replace(/-/g, "+").replace(/_/g, "/").padEnd(Math.ceil(part.length / 4) * 4, "="));
  return JSON.parse(json);
}
