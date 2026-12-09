-- Nudge · Borrado automático de cuentas sin uso.
-- Ejecuta este archivo completo en Supabase > SQL Editor (es seguro repetirlo).
-- Requiere: haber configurado push (usa el mismo secreto de Vault
-- push_webhook_secret y la URL push_function_url para encontrar la función),
-- la extensión pg_cron (Database > Extensions) y desplegar la Edge Function
-- purge-inactive con verificación de JWT desactivada.

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- Última actividad de cada cuenta, solo con precisión de día: el servidor no
-- necesita saber a qué hora usas la app. Tabla aparte de profiles para que
-- tus contactos nunca la puedan leer.
create table if not exists public.account_activity (
  user_id           uuid primary key references auth.users (id) on delete cascade,
  last_active_on    date not null default current_date,
  inactivity_months smallint not null default 1 check (inactivity_months in (1, 3, 6))
);

alter table public.account_activity enable row level security;

drop policy if exists "account_activity_select_own" on public.account_activity;
create policy "account_activity_select_own" on public.account_activity
  for select to authenticated using (user_id = auth.uid());

-- Las cuentas que ya existen empiezan a contar desde hoy.
insert into public.account_activity (user_id)
  select id from auth.users
  on conflict (user_id) do nothing;

-- La app lo llama al abrirse. Devuelve el plazo elegido (meses).
create or replace function public.touch_activity()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_months integer;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  insert into public.account_activity (user_id, last_active_on)
  values (auth.uid(), current_date)
  on conflict (user_id) do update set last_active_on = current_date
  returning inactivity_months into v_months;
  return v_months;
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
  if p_months not in (1, 3, 6) then raise exception 'invalid_months'; end if;
  insert into public.account_activity (user_id, last_active_on, inactivity_months)
  values (auth.uid(), current_date, p_months::smallint)
  on conflict (user_id) do update
    set inactivity_months = excluded.inactivity_months, last_active_on = current_date;
end;
$$;

revoke all on function public.touch_activity() from public, anon;
revoke all on function public.set_inactivity_months(integer) from public, anon;
grant execute on function public.touch_activity() to authenticated;
grant execute on function public.set_inactivity_months(integer) to authenticated;

-- Solo para la Edge Function (service_role): cuentas vencidas.
create or replace function public.inactive_accounts()
returns setof uuid
language sql
stable
security definer
set search_path = public
as $$
  select user_id from public.account_activity
  where last_active_on < current_date - make_interval(months => inactivity_months)
  limit 200;
$$;

-- Archivos cifrados pendientes que la cuenta envió o recibió
-- (encrypted-drawings/<destinatario>/<remitente>/...).
create or replace function public.inactive_account_files(p_user uuid)
returns setof text
language sql
stable
security definer
set search_path = public, storage
as $$
  select name from storage.objects
  where bucket_id = 'encrypted-drawings'
    and ((storage.foldername(name))[1] = p_user::text or (storage.foldername(name))[2] = p_user::text);
$$;

-- Filas de la cuenta en las tablas de la app (antes de borrar el usuario).
create or replace function public.purge_account_rows(p_user uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  delete from public.pending_messages where sender_id = p_user or recipient_id = p_user;
  delete from public.contacts where user_id = p_user or contact_id = p_user;
  delete from public.blocked_users where blocker_id = p_user or blocked_id = p_user;
  delete from public.profiles where id = p_user;
end;
$$;

revoke all on function public.inactive_accounts() from public, anon, authenticated;
revoke all on function public.inactive_account_files(uuid) from public, anon, authenticated;
revoke all on function public.purge_account_rows(uuid) from public, anon, authenticated;
grant execute on function public.inactive_accounts() to service_role;
grant execute on function public.inactive_account_files(uuid) to service_role;
grant execute on function public.purge_account_rows(uuid) to service_role;

-- Una vez al día (04:17 UTC) se llama a la Edge Function.
create or replace function public.run_inactivity_purge()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_url    text;
  v_secret text;
begin
  select replace(decrypted_secret, '/functions/v1/push', '/functions/v1/purge-inactive') into v_url
    from vault.decrypted_secrets where name = 'push_function_url';
  select decrypted_secret into v_secret
    from vault.decrypted_secrets where name = 'push_webhook_secret';
  if v_url is null or v_secret is null then return; end if;
  perform net.http_post(
    url     := v_url,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-purge-secret', v_secret),
    body    := '{}'::jsonb
  );
end;
$$;

revoke all on function public.run_inactivity_purge() from public, anon, authenticated;

select cron.unschedule(jobid) from cron.job where jobname = 'nudge-purge-inactive';
select cron.schedule('nudge-purge-inactive', '17 4 * * *', $$select public.run_inactivity_purge()$$);
