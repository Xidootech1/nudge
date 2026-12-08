-- Nudge · Notificaciones push (FCM) que solo despiertan el teléfono.
-- Ejecuta este archivo completo en Supabase > SQL Editor. Es seguro ejecutarlo
-- más de una vez y no modifica tus tablas existentes.
--
-- Antes, una sola vez, guarda en Vault la URL de la función y el secreto
-- compartido (el mismo valor que PUSH_WEBHOOK_SECRET en la Edge Function):
--   select vault.create_secret('https://TU-PROYECTO.supabase.co/functions/v1/push', 'push_function_url');
--   select vault.create_secret('UNA-CADENA-ALEATORIA-LARGA', 'push_webhook_secret');

create extension if not exists pg_net;

-- Token FCM de cada teléfono. Un usuario puede tener varios.
create table if not exists public.device_tokens (
  token      text primary key,
  user_id    uuid not null references auth.users (id) on delete cascade,
  platform   text not null check (platform in ('android', 'ios')),
  updated_at timestamptz not null default now()
);
create index if not exists device_tokens_user_id_idx on public.device_tokens (user_id);

alter table public.device_tokens enable row level security;

drop policy if exists "device_tokens_select_own" on public.device_tokens;
create policy "device_tokens_select_own" on public.device_tokens
  for select to authenticated using (user_id = auth.uid());

drop policy if exists "device_tokens_delete_own" on public.device_tokens;
create policy "device_tokens_delete_own" on public.device_tokens
  for delete to authenticated using (user_id = auth.uid());

-- Alta o actualización del token. Si el mismo teléfono cambia de cuenta,
-- el token pasa a la cuenta actual.
create or replace function public.register_device_token(p_token text, p_platform text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  insert into public.device_tokens (token, user_id, platform, updated_at)
  values (p_token, auth.uid(), p_platform, now())
  on conflict (token) do update
    set user_id = excluded.user_id, platform = excluded.platform, updated_at = now();
end;
$$;

revoke all on function public.register_device_token(text, text) from public, anon;
grant execute on function public.register_device_token(text, text) to authenticated;

-- Cada sobre nuevo despierta al destinatario. Solo se envía su id a la
-- Edge Function: nunca el contenido, el tipo ni el remitente.
create or replace function public.notify_pending_message()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_url    text;
  v_secret text;
begin
  if exists (
    select 1 from public.blocked_users
    where blocker_id = new.recipient_id and blocked_id = new.sender_id
  ) then
    return new;
  end if;

  select decrypted_secret into v_url
    from vault.decrypted_secrets where name = 'push_function_url';
  select decrypted_secret into v_secret
    from vault.decrypted_secrets where name = 'push_webhook_secret';
  if v_url is null or v_secret is null then
    return new; -- push aún no configurado: el mensaje llega al abrir la app
  end if;

  perform net.http_post(
    url     := v_url,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret),
    body    := jsonb_build_object('recipient_id', new.recipient_id)
  );
  return new;
end;
$$;

revoke all on function public.notify_pending_message() from public, anon, authenticated;

drop trigger if exists on_pending_message_inserted on public.pending_messages;
create trigger on_pending_message_inserted
  after insert on public.pending_messages
  for each row execute function public.notify_pending_message();
