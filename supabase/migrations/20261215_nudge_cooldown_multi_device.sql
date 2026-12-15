-- Zumbidos con varios dispositivos.
--
-- La regla de 5 segundos entre zumbidos se creó antes de que un mensaje
-- viajara como un sobre por dispositivo (PR #7). Un zumbido se inserta con
-- una fila por cada dispositivo del contacto y otra por cada uno de mis
-- otros dispositivos, todas en un mismo INSERT: la segunda fila chocaba con
-- la primera y el zumbido fallaba con "Nudge cooldown activo".
--
-- Ahora solo cuentan los zumbidos de envíos anteriores (created_at < now(),
-- y now() es la hora de la transacción, igual para todas las filas de un
-- mismo envío). La espera de 5 segundos entre zumbidos distintos se mantiene.
-- Esta función y su trigger existían solo en la base; quedan versionados aquí.

CREATE OR REPLACE FUNCTION public.enforce_nudge_cooldown()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = public
AS $function$
BEGIN
  IF NEW.msg_type IN ('nudge', 'super_nudge') THEN
    IF EXISTS (
      SELECT 1 FROM public.pending_messages
      WHERE sender_id = NEW.sender_id
        AND recipient_id = NEW.recipient_id
        AND msg_type IN ('nudge', 'super_nudge')
        AND created_at > now() - interval '5 seconds'
        AND created_at < now()
    ) THEN
      RAISE EXCEPTION 'Nudge cooldown activo: espera 5 segundos.';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS check_nudge_cooldown ON public.pending_messages;
CREATE TRIGGER check_nudge_cooldown
  BEFORE INSERT ON public.pending_messages
  FOR EACH ROW EXECUTE FUNCTION public.enforce_nudge_cooldown();
