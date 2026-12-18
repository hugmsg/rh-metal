-- Audit du 16/12, N3 : le signal du kiosque ne prouve pas que les badges passent
-- (lecteur USB débranché ou en panne = signal normal, aucun badge).
-- kiosque_surveillance() renvoie aussi le nombre de badgeages du jour (heure de Paris,
-- badge direct ou hors connexion) et si le jour est férié : masterfile/surveillance_kiosque.js
-- envoie un mail si aucun badge n'est arrivé à 9 h un jour ouvré.

CREATE OR REPLACE FUNCTION public.kiosque_surveillance()
RETURNS jsonb
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT jsonb_build_object(
    'vu_le',   (SELECT vu_le FROM kiosque_etat WHERE id = 1),
    'silence', (SELECT floor(extract(epoch FROM now() - vu_le) / 60)::int FROM kiosque_etat WHERE id = 1),
    'badges_jour', (SELECT count(*) FROM pointages
                     WHERE source IN ('nfc', 'nfc_differe')
                       AND horodatage >= (date_trunc('day', now() AT TIME ZONE 'Europe/Paris') AT TIME ZONE 'Europe/Paris')),
    'ferie', EXISTS (SELECT 1 FROM jours_feries
                      WHERE date = (now() AT TIME ZONE 'Europe/Paris')::date));
$$;
REVOKE ALL ON FUNCTION public.kiosque_surveillance() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kiosque_surveillance() TO service_role;
