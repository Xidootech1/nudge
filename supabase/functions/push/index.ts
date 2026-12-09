// Nudge · Edge Function "push": despierta los teléfonos del destinatario con
// un aviso FCM vacío ({type: "sync"}). Nada del mensaje pasa por Google.
//
// Secretos necesarios (Supabase > Edge Functions > Secrets):
//   FCM_SERVICE_ACCOUNT  JSON completo de la cuenta de servicio de Firebase
//   PUSH_WEBHOOK_SECRET  el mismo valor guardado en Vault como push_webhook_secret
// Desplegar con verificación de JWT desactivada (la protege x-push-secret).

import { createClient } from "npm:@supabase/supabase-js@2";
import { JWT } from "npm:google-auth-library@10";

const sa = JSON.parse(Deno.env.get("FCM_SERVICE_ACCOUNT")!);
const WEBHOOK_SECRET = Deno.env.get("PUSH_WEBHOOK_SECRET")!;
const supabase = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
);
const FCM_URL = `https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`;

let cached: { token: string; exp: number } | null = null;
async function accessToken(): Promise<string> {
  if (cached && cached.exp > Date.now() + 60_000) return cached.token;
  const jwt = new JWT({
    email: sa.client_email,
    key: sa.private_key,
    scopes: ["https://www.googleapis.com/auth/firebase.messaging"],
  });
  const t = await jwt.authorize();
  cached = { token: t.access_token!, exp: t.expiry_date ?? Date.now() + 3_000_000 };
  return cached.token;
}

function sameSecret(a: string | null, b: string): boolean {
  if (a === null || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

Deno.serve(async (req) => {
  if (req.method !== "POST" || !sameSecret(req.headers.get("x-push-secret"), WEBHOOK_SECRET)) {
    return new Response("forbidden", { status: 403 });
  }
  const { recipient_id, recipient_device } = await req.json();
  if (typeof recipient_id !== "string") return new Response("bad request", { status: 400 });

  // Solo se despierta el dispositivo al que va el sobre (cada uno tiene el suyo).
  let query = supabase.from("device_tokens").select("token").eq("user_id", recipient_id);
  if (typeof recipient_device === "number") {
    query = query.or(`device_id.eq.${recipient_device},device_id.is.null`);
  }
  const { data: rows, error } = await query;
  if (error) return new Response(error.message, { status: 500 });
  if (!rows?.length) return new Response("no tokens");

  const bearer = await accessToken();
  await Promise.all(rows.map(async ({ token }) => {
    const res = await fetch(FCM_URL, {
      method: "POST",
      headers: { Authorization: `Bearer ${bearer}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        message: {
          token,
          // Solo data: sin bloque "notification", Google no ve ningún texto.
          data: { type: "sync" },
          android: { priority: "HIGH", collapse_key: "sync", ttl: "86400s" },
          apns: { headers: { "apns-priority": "5", "apns-push-type": "background" },
                  payload: { aps: { "content-available": 1 } } },
        },
      }),
    });
    if (!res.ok) {
      const body = await res.text();
      if (res.status === 404 || body.includes("UNREGISTERED")) {
        await supabase.from("device_tokens").delete().eq("token", token);
      } else {
        console.error("FCM error", res.status, body);
      }
    }
  }));
  return new Response("ok");
});
