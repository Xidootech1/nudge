-- Arreglo de la revisión (punto 8): signal_are_contacts solo responde si
-- quien pregunta es una de las dos personas. Antes cualquier usuario con
-- sesión podía preguntar por cualquier par y armar la lista de contactos
-- de otros.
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
