-- 2026-12-15 : signal de vie du kiosque de pointage. La page ?kiosk=1 appelle
-- kiosque_signal() toutes les 5 minutes ; Apps Script (masterfile/surveillance_kiosque.js)
-- lit kiosque_surveillance() et envoie un mail si le signal s'arrête.

CREATE TABLE IF NOT EXISTS public.kiosque_etat (
  id    smallint PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  vu_le timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.kiosque_etat ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.kiosque_etat FROM PUBLIC, anon, authenticated;

-- Compte kiosque seulement : un admin qui ouvre la page du kiosque sur son PC
-- ne doit pas masquer une panne du vrai kiosque.
CREATE OR REPLACE FUNCTION public.kiosque_signal()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
BEGIN
  IF NOT public._est_kiosque() THEN
    RAISE EXCEPTION 'Réservé au kiosque de pointage' USING ERRCODE = '42501';
  END IF;
  INSERT INTO kiosque_etat (id, vu_le) VALUES (1, now())
  ON CONFLICT (id) DO UPDATE SET vu_le = now();
END;
$$;
REVOKE ALL ON FUNCTION public.kiosque_signal() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.kiosque_signal() TO authenticated, service_role;

-- vu_le null = kiosque jamais vu (surveillance pas encore en service).
CREATE OR REPLACE FUNCTION public.kiosque_surveillance()
RETURNS jsonb
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT jsonb_build_object(
    'vu_le',   (SELECT vu_le FROM kiosque_etat WHERE id = 1),
    'silence', (SELECT floor(extract(epoch FROM now() - vu_le) / 60)::int FROM kiosque_etat WHERE id = 1));
$$;
REVOKE ALL ON FUNCTION public.kiosque_surveillance() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosque_surveillance() TO service_role;
