-- Nudge · Protocolo Signal: llaves públicas de cada usuario.
-- Ejecuta este archivo completo en Supabase > SQL Editor. Es seguro ejecutarlo
-- más de una vez. Solo AGREGA tablas y funciones nuevas: no modifica
-- profiles, contacts, pending_messages ni blocked_users.
--
-- El servidor solo guarda llaves PÚBLICAS. Las privadas nunca salen del teléfono.

-- Paquete de llaves de cada usuario (identidad + pre-llave firmada + pre-llave
-- post-cuántica Kyber de último recurso).
create table if not exists public.signal_identities (
  user_id            uuid primary key references auth.users (id) on delete cascade,
  registration_id    integer not null,
  device_id          integer not null default 1,
  identity_key       text not null,
  signed_prekey_id   integer not null,
  signed_prekey      text not null,
  signed_prekey_sig  text not null,
  kyber_prekey_id    integer not null,
  kyber_prekey       text not null,
  kyber_prekey_sig   text not null,
  updated_at         timestamptz not null default now()
);

-- Pre-llaves de un solo uso. Cada una se entrega una vez y se borra.
create table if not exists public.signal_one_time_prekeys (
  user_id     uuid not null references auth.users (id) on delete cascade,
  key_id      integer not null,
  public_key  text not null,
  primary key (user_id, key_id)
);

alter table public.signal_identities       enable row level security;
alter table public.signal_one_time_prekeys enable row level security;

-- ¿Somos contactos aceptados?
create or replace function public.signal_are_contacts(a uuid, b uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select auth.uid() in (a, b) and exists (
    select 1 from public.contacts c
    where c.status = 'accepted'
      and ((c.user_id = a and c.contact_id = b) or (c.user_id = b and c.contact_id = a))
  );
$$;

-- Identidades: cada quien administra la suya; los contactos aceptados pueden
-- leer la identidad pública (para verificar números de seguridad).
drop policy if exists "signal_identities_select" on public.signal_identities;
create policy "signal_identities_select" on public.signal_identities
  for select to authenticated
  using (user_id = auth.uid() or public.signal_are_contacts(auth.uid(), user_id));

drop policy if exists "signal_identities_insert" on public.signal_identities;
create policy "signal_identities_insert" on public.signal_identities
  for insert to authenticated with check (user_id = auth.uid());

drop policy if exists "signal_identities_update" on public.signal_identities;
create policy "signal_identities_update" on public.signal_identities
  for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists "signal_identities_delete" on public.signal_identities;
create policy "signal_identities_delete" on public.signal_identities
  for delete to authenticated using (user_id = auth.uid());

-- Pre-llaves de un solo uso: solo el dueño las ve, sube o borra.
-- Los demás las obtienen únicamente con claim_prekey_bundle().
drop policy if exists "signal_otpk_owner" on public.signal_one_time_prekeys;
create policy "signal_otpk_owner" on public.signal_one_time_prekeys
  for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

-- Entrega el paquete de llaves de un contacto y consume una pre-llave de un solo uso.
-- Solo funciona entre contactos aceptados y si esa persona no te bloqueó.
create or replace function public.claim_prekey_bundle(p_user uuid)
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
  if me is null then raise exception 'not_authenticated'; end if;
  if not public.signal_are_contacts(me, p_user) then raise exception 'not_a_contact'; end if;
  if exists (select 1 from public.blocked_users where blocker_id = p_user and blocked_id = me) then
    raise exception 'not_a_contact';
  end if;

  select * into ident from public.signal_identities where user_id = p_user;
  if not found then raise exception 'no_signal_identity'; end if;

  delete from public.signal_one_time_prekeys
  where ctid = (
    select ctid from public.signal_one_time_prekeys
    where user_id = p_user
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

revoke all on function public.signal_are_contacts(uuid, uuid) from public, anon;
revoke all on function public.claim_prekey_bundle(uuid)       from public, anon;
grant execute on function public.signal_are_contacts(uuid, uuid) to authenticated;
grant execute on function public.claim_prekey_bundle(uuid)       to authenticated;
