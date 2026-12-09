-- Nudge · Varios dispositivos por cuenta.
-- Ejecuta este archivo completo en Supabase > SQL Editor (es seguro repetirlo),
-- DESPUÉS de 20261211_two_factor.sql y al mismo tiempo que instalas la versión
-- nueva de la app: las versiones anteriores dejan de poder leer el buzón.
--
-- Cada dispositivo tiene su propia llave Signal y su propio buzón. Un
-- dispositivo nuevo recibe mensajes enseguida, pero durante 24 h no puede
-- hacer cambios de seguridad (cerrar otras sesiones, borrar la cuenta,
-- cambiar el plazo de inactividad). Cerrar la sesión de un dispositivo lo
-- deja sin acceso a nada al instante, aunque su sesión de Auth siga viva.

create extension if not exists pgcrypto with schema extensions;

create table if not exists public.devices (
  user_id      uuid not null references auth.users (id) on delete cascade,
  device_id    integer not null check (device_id between 1 and 16383),
  secret_hash  text not null,
  name         text not null default 'Dispositivo' check (char_length(name) <= 60),
  platform     text,
  session_id   uuid,
  created_at   timestamptz not null default now(),
  trusted_at   timestamptz not null default now(),
  last_seen_on date not null default current_date,
  removed_at   timestamptz,
  primary key (user_id, device_id)
);
create unique index if not exists devices_secret_idx on public.devices (user_id, secret_hash);
create index if not exists devices_session_idx on public.devices (session_id);

alter table public.devices enable row level security;

drop policy if exists "devices_select_own" on public.devices;
create policy "devices_select_own" on public.devices
  for select to authenticated using (user_id = auth.uid());

-- El dispositivo de la sesión actual (null si no está registrado o se cerró).
create or replace function public.nudge_my_device()
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select d.device_id from public.devices d
  where d.user_id = auth.uid()
    and d.session_id = nullif(auth.jwt() ->> 'session_id', '')::uuid
    and d.removed_at is null;
$$;

create or replace function public.nudge_device_trusted()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select d.trusted_at <= now() from public.devices d
    where d.user_id = auth.uid()
      and d.session_id = nullif(auth.jwt() ->> 'session_id', '')::uuid
      and d.removed_at is null), false);
$$;

revoke all on function public.nudge_my_device() from public, anon;
revoke all on function public.nudge_device_trusted() from public, anon;
grant execute on function public.nudge_my_device() to authenticated;
grant execute on function public.nudge_device_trusted() to authenticated;

-- Registra este dispositivo (o lo vuelve a unir a la sesión nueva tras
-- iniciar sesión otra vez). p_secret vive solo en el llavero del teléfono.
-- p_identity_key: si coincide con la llave publicada como dispositivo 1 (la
-- versión de un solo dispositivo), este teléfono se queda con el número 1 y
-- sus contactos no ven ningún cambio.
create or replace function public.register_device(
  p_secret text, p_name text, p_platform text, p_identity_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  me     uuid := auth.uid();
  sid    uuid := nullif(auth.jwt() ->> 'session_id', '')::uuid;
  h      text;
  d      public.devices;
  new_id integer;
  first  boolean;
begin
  if me is null or sid is null then raise exception 'not_authenticated'; end if;
  if not public.nudge_aal_ok() then raise exception 'mfa_required'; end if;
  if p_secret is null or length(p_secret) < 32 then raise exception 'invalid_secret'; end if;
  h := encode(digest(p_secret, 'sha256'), 'hex');

  -- Una sesión pertenece a un solo dispositivo.
  update public.devices set session_id = null where session_id = sid and secret_hash <> h;

  select * into d from public.devices where user_id = me and secret_hash = h;
  if found then
    if d.removed_at is not null then
      return jsonb_build_object('status', 'removed');
    end if;
    update public.devices
      set session_id = sid, last_seen_on = current_date,
          name = coalesce(nullif(left(p_name, 60), ''), name), platform = coalesce(p_platform, platform)
      where user_id = me and device_id = d.device_id
      returning * into d;
  else
    first := not exists (select 1 from public.devices where user_id = me and removed_at is null);
    if p_identity_key is not null
       and not exists (select 1 from public.devices where user_id = me and device_id = 1)
       and exists (select 1 from public.signal_identities
                   where user_id = me and device_id = 1 and identity_key = p_identity_key) then
      new_id := 1;
      first := true; -- era el dispositivo de siempre: ya es de confianza
    else
      select coalesce(max(device_id), 1) + 1 into new_id from public.devices where user_id = me;
    end if;
    insert into public.devices (user_id, device_id, secret_hash, name, platform, session_id, trusted_at)
    values (me, new_id, h, coalesce(nullif(left(p_name, 60), ''), 'Dispositivo'), p_platform, sid,
            case when first then now() else now() + interval '24 hours' end)
    returning * into d;
  end if;

  return jsonb_build_object(
    'status', 'ok', 'device_id', d.device_id, 'trusted_at', d.trusted_at, 'created_at', d.created_at);
end;
$$;

revoke all on function public.register_device(text, text, text, text) from public, anon;
grant execute on function public.register_device(text, text, text, text) to authenticated;

-- Cierra la sesión de un dispositivo. Para cerrar OTRO, este debe llevar
-- más de 24 h registrado. Se borran sus llaves, su buzón y su aviso push.
create or replace function public.remove_device(p_device_id integer)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  me   uuid := auth.uid();
  mine integer := public.nudge_my_device();
  sid  uuid;
begin
  if me is null or mine is null then raise exception 'not_authenticated'; end if;
  if not public.nudge_aal_ok() then raise exception 'mfa_required'; end if;
  if p_device_id <> mine and not public.nudge_device_trusted() then
    raise exception 'device_not_trusted_yet';
  end if;

  select session_id into sid from public.devices
    where user_id = me and device_id = p_device_id and removed_at is null;
  update public.devices set removed_at = now(), session_id = null
    where user_id = me and device_id = p_device_id and removed_at is null;
  -- Además se intenta cerrar su sesión de Auth (si este rol tiene permiso).
  -- Aunque no lo tenga, sin fila activa en devices ya no lee ni escribe nada.
  if sid is not null then
    begin
      delete from auth.sessions where id = sid and user_id = me;
    exception when others then
      null;
    end;
  end if;
  delete from public.signal_identities where user_id = me and device_id = p_device_id;
  delete from public.signal_one_time_prekeys where user_id = me and device_id = p_device_id;
  delete from public.device_tokens where user_id = me and device_id = p_device_id;
  delete from public.pending_messages where recipient_id = me and recipient_device = p_device_id;
end;
$$;

create or replace function public.rename_device(p_device_id integer, p_name text)
returns void
language sql
security definer
set search_path = public
as $$
  update public.devices set name = left(coalesce(nullif(p_name, ''), name), 60)
  where user_id = auth.uid() and device_id = p_device_id and removed_at is null
    and public.nudge_my_device() is not null and public.nudge_aal_ok();
$$;

revoke all on function public.remove_device(integer) from public, anon;
revoke all on function public.rename_device(integer, text) from public, anon;
grant execute on function public.remove_device(integer) to authenticated;
grant execute on function public.rename_device(integer, text) to authenticated;

-- ───────────── Llaves Signal por dispositivo ─────────────

alter table public.signal_identities drop constraint if exists signal_identities_pkey;
alter table public.signal_identities add primary key (user_id, device_id);

alter table public.signal_one_time_prekeys add column if not exists device_id integer not null default 1;
alter table public.signal_one_time_prekeys drop constraint if exists signal_one_time_prekeys_pkey;
alter table public.signal_one_time_prekeys add primary key (user_id, device_id, key_id);

-- Cada dispositivo solo puede escribir sus propias llaves.
drop policy if exists "signal_identities_insert" on public.signal_identities;
create policy "signal_identities_insert" on public.signal_identities
  for insert to authenticated with check (user_id = auth.uid() and device_id = public.nudge_my_device());

drop policy if exists "signal_identities_update" on public.signal_identities;
create policy "signal_identities_update" on public.signal_identities
  for update to authenticated
  using (user_id = auth.uid() and device_id = public.nudge_my_device())
  with check (user_id = auth.uid() and device_id = public.nudge_my_device());

drop policy if exists "signal_identities_delete" on public.signal_identities;
create policy "signal_identities_delete" on public.signal_identities
  for delete to authenticated using (user_id = auth.uid() and device_id = public.nudge_my_device());

drop policy if exists "signal_otpk_owner" on public.signal_one_time_prekeys;
create policy "signal_otpk_owner" on public.signal_one_time_prekeys
  for all to authenticated
  using (user_id = auth.uid() and device_id = public.nudge_my_device())
  with check (user_id = auth.uid() and device_id = public.nudge_my_device());

-- Dispositivos activos de un contacto (o los propios) con su llave pública.
create or replace function public.active_devices(p_user uuid)
returns table (device_id integer, identity_key text)
language sql
stable
security definer
set search_path = public
as $$
  select d.device_id, s.identity_key
  from public.devices d
  join public.signal_identities s on s.user_id = d.user_id and s.device_id = d.device_id
  where d.user_id = p_user and d.removed_at is null
    and public.nudge_my_device() is not null
    and (p_user = auth.uid() or public.signal_are_contacts(auth.uid(), p_user))
    and not exists (
      select 1 from public.blocked_users b
      where (b.blocker_id = p_user and b.blocked_id = auth.uid())
         or (b.blocker_id = auth.uid() and b.blocked_id = p_user)
    )
  order by d.device_id;
$$;

-- Paquete de llaves de UN dispositivo; consume una pre-llave de un solo uso.
create or replace function public.claim_device_bundle(p_user uuid, p_device integer)
returns jsonb
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  me     uuid := auth.uid();
  ident  public.signal_identities;
  otpk   public.signal_one_time_prekeys;
begin
  if me is null or public.nudge_my_device() is null then raise exception 'not_authenticated'; end if;
  if p_user <> me and not public.signal_are_contacts(me, p_user) then raise exception 'not_a_contact'; end if;
  -- Un bloqueo en cualquier dirección corta el acceso a las llaves.
  if exists (
    select 1 from public.blocked_users
    where (blocker_id = p_user and blocked_id = me)
       or (blocker_id = me and blocked_id = p_user)
  ) then
    raise exception 'not_a_contact';
  end if;
  if not exists (select 1 from public.devices
                 where user_id = p_user and device_id = p_device and removed_at is null) then
    raise exception 'no_such_device';
  end if;

  select * into ident from public.signal_identities where user_id = p_user and device_id = p_device;
  if not found then raise exception 'no_signal_identity'; end if;

  delete from public.signal_one_time_prekeys
  where ctid = (
    select ctid from public.signal_one_time_prekeys
    where user_id = p_user and device_id = p_device
    order by key_id
    limit 1
    for update skip locked
  )
  returning * into otpk;

  return jsonb_build_object(
    'registration_id',   ident.registration_id,
    'device_id',         ident.device_id,
    'identity_key',      ident.identity_key,
    'signed_prekey_id',  ident.signed_prekey_id,
    'signed_prekey',     ident.signed_prekey,
    'signed_prekey_sig', ident.signed_prekey_sig,
    'kyber_prekey_id',   ident.kyber_prekey_id,
    'kyber_prekey',      ident.kyber_prekey,
    'kyber_prekey_sig',  ident.kyber_prekey_sig,
    'prekey_id',         otpk.key_id,
    'prekey',            otpk.public_key
  );
end;
$$;

revoke all on function public.active_devices(uuid) from public, anon;
revoke all on function public.claim_device_bundle(uuid, integer) from public, anon;
grant execute on function public.active_devices(uuid) to authenticated;
grant execute on function public.claim_device_bundle(uuid, integer) to authenticated;

-- La versión de un solo dispositivo ya no se usa.
revoke all on function public.claim_prekey_bundle(uuid) from authenticated;

-- ───────────── Buzón por dispositivo ─────────────

alter table public.pending_messages add column if not exists recipient_device integer;
alter table public.pending_messages add column if not exists sender_device integer;
create index if not exists pending_messages_device_idx on public.pending_messages (recipient_id, recipient_device);

-- Copias para tus otros dispositivos (lo que envías aparece en todos).
drop policy if exists "pending_messages_insert_self_sync" on public.pending_messages;
create policy "pending_messages_insert_self_sync" on public.pending_messages
  for insert to authenticated
  with check (sender_id = auth.uid() and recipient_id = auth.uid());

-- Archivos de esas copias: carpeta <yo>/<yo>/ del bucket.
drop policy if exists "drawings_self_sync_insert" on storage.objects;
create policy "drawings_self_sync_insert" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'encrypted-drawings'
              and (storage.foldername(name))[1] = auth.uid()::text
              and (storage.foldername(name))[2] = auth.uid()::text);

drop policy if exists "drawings_recipient_read_delete" on storage.objects;
create policy "drawings_recipient_read_delete" on storage.objects
  for select to authenticated
  using (bucket_id = 'encrypted-drawings' and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists "drawings_recipient_delete" on storage.objects;
create policy "drawings_recipient_delete" on storage.objects
  for delete to authenticated
  using (bucket_id = 'encrypted-drawings' and (storage.foldername(name))[1] = auth.uid()::text);

-- ───────────── Avisos push por dispositivo ─────────────

alter table public.device_tokens add column if not exists device_id integer;

create or replace function public.register_device_token(p_token text, p_platform text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  mine integer := public.nudge_my_device();
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if not public.nudge_aal_ok() then raise exception 'mfa_required'; end if;
  if mine is null then raise exception 'device_not_registered'; end if;
  insert into public.device_tokens (token, user_id, platform, device_id, updated_at)
  values (p_token, auth.uid(), p_platform, mine, now())
  on conflict (token) do update
    set user_id = excluded.user_id, platform = excluded.platform,
        device_id = excluded.device_id, updated_at = now();
end;
$$;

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
  if new.sender_id <> new.recipient_id and exists (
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
    return new;
  end if;

  perform net.http_post(
    url     := v_url,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret),
    body    := jsonb_build_object('recipient_id', new.recipient_id, 'recipient_device', new.recipient_device)
  );
  return new;
end;
$$;

-- ───────────── Cambios de seguridad: solo dispositivos de confianza ─────────────

create or replace function public.set_inactivity_months(p_months integer)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if not public.nudge_aal_ok() then raise exception 'mfa_required'; end if;
  if not public.nudge_device_trusted() then raise exception 'device_not_trusted_yet'; end if;
  if p_months not in (1, 3, 6) then raise exception 'invalid_months'; end if;
  insert into public.account_activity (user_id, last_active_on, inactivity_months)
  values (auth.uid(), current_date, p_months::smallint)
  on conflict (user_id) do update
    set inactivity_months = excluded.inactivity_months, last_active_on = current_date;
end;
$$;

-- ───────────── Sin dispositivo registrado, sin datos ─────────────
-- Igual que la de 2FA: se suma con AND a las políticas de cada tabla.

create or replace function public.nudge_access_ok()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.nudge_aal_ok() and public.nudge_my_device() is not null;
$$;

revoke all on function public.nudge_access_ok() from public, anon;
grant execute on function public.nudge_access_ok() to authenticated;

do $$
declare
  t text;
begin
  foreach t in array array[
    'profiles', 'contacts', 'pending_messages', 'blocked_users', 'user_reports',
    'signal_identities', 'signal_one_time_prekeys', 'device_tokens', 'account_activity', 'devices'
  ] loop
    if to_regclass('public.' || t) is not null then
      execute format('drop policy if exists "nudge_require_mfa" on public.%I', t);
      execute format(
        'create policy "nudge_require_mfa" on public.%I as restrictive for all to authenticated '
        'using ((select public.nudge_access_ok())) with check ((select public.nudge_access_ok()))', t);
    end if;
  end loop;
end;
$$;

drop policy if exists "nudge_require_mfa_drawings" on storage.objects;
create policy "nudge_require_mfa_drawings" on storage.objects
  as restrictive for all to authenticated
  using (bucket_id <> 'encrypted-drawings' or (select public.nudge_access_ok()))
  with check (bucket_id <> 'encrypted-drawings' or (select public.nudge_access_ok()));
