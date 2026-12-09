-- Arreglo del informe de desviaciones (9 de diciembre de 2026):
-- claim_prekey_bundle solo revisaba si el contacto te bloqueó a ti. Si tú lo
-- habías bloqueado, igual podías reclamar su paquete y gastarle una pre-llave
-- de un solo uso. Ahora un bloqueo en cualquier dirección corta el acceso.
-- Idempotente: se puede ejecutar más de una vez. Correr después de
-- 20261209_audit_fixes.sql.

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
  if exists (
    select 1 from public.blocked_users
    where (blocker_id = p_user and blocked_id = me)
       or (blocker_id = me and blocked_id = p_user)
  ) then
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

revoke all on function public.claim_prekey_bundle(uuid) from public, anon;
grant execute on function public.claim_prekey_bundle(uuid) to authenticated;
