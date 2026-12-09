-- Nudge · Verificación en dos pasos (TOTP) obligatoria en el servidor.
-- Ejecuta este archivo completo en Supabase > SQL Editor (es seguro repetirlo).
-- Antes: Authentication > Multi-Factor > activar "TOTP (App Authenticator)".
--
-- Quien activó 2FA solo puede leer o escribir datos con una sesión que pasó
-- el código (aal2). Así, con la contraseña robada no basta: la app pide el
-- código, y aunque alguien se la salte, el servidor no entrega nada.

create or replace function public.nudge_aal_ok()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
      or not exists (
        select 1 from auth.mfa_factors f
        where f.user_id = auth.uid() and f.status = 'verified'
      );
$$;

revoke all on function public.nudge_aal_ok() from public, anon;
grant execute on function public.nudge_aal_ok() to authenticated;

-- Política "restrictiva": se suma (con AND) a las que ya tiene cada tabla.
do $$
declare
  t text;
begin
  foreach t in array array[
    'profiles', 'contacts', 'pending_messages', 'blocked_users', 'user_reports',
    'signal_identities', 'signal_one_time_prekeys', 'device_tokens', 'account_activity'
  ] loop
    if to_regclass('public.' || t) is not null then
      execute format('drop policy if exists "nudge_require_mfa" on public.%I', t);
      execute format(
        'create policy "nudge_require_mfa" on public.%I as restrictive for all to authenticated '
        'using ((select public.nudge_aal_ok())) with check ((select public.nudge_aal_ok()))', t);
    end if;
  end loop;
end;
$$;

drop policy if exists "nudge_require_mfa_drawings" on storage.objects;
create policy "nudge_require_mfa_drawings" on storage.objects
  as restrictive for all to authenticated
  using (bucket_id <> 'encrypted-drawings' or (select public.nudge_aal_ok()))
  with check (bucket_id <> 'encrypted-drawings' or (select public.nudge_aal_ok()));

-- Las funciones "security definer" se saltan las políticas: se comprueba aquí.
create or replace function public.signal_are_contacts(a uuid, b uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select auth.uid() in (a, b) and public.nudge_aal_ok() and exists (
    select 1 from public.contacts c
    where c.status = 'accepted'
      and ((c.user_id = a and c.contact_id = b) or (c.user_id = b and c.contact_id = a))
  );
$$;

create or replace function public.register_device_token(p_token text, p_platform text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if not public.nudge_aal_ok() then raise exception 'mfa_required'; end if;
  insert into public.device_tokens (token, user_id, platform, updated_at)
  values (p_token, auth.uid(), p_platform, now())
  on conflict (token) do update
    set user_id = excluded.user_id, platform = excluded.platform, updated_at = now();
end;
$$;

create or replace function public.set_inactivity_months(p_months integer)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if not public.nudge_aal_ok() then raise exception 'mfa_required'; end if;
  if p_months not in (1, 3, 6) then raise exception 'invalid_months'; end if;
  insert into public.account_activity (user_id, last_active_on, inactivity_months)
  values (auth.uid(), current_date, p_months::smallint)
  on conflict (user_id) do update
    set inactivity_months = excluded.inactivity_months, last_active_on = current_date;
end;
$$;
