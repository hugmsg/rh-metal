-- Audit A13 (14/12 et 16/12) : le widget iPhone acceptait le jeton d'un admin RH sorti de
-- l'effectif, sans regarder sa date de sortie. Décision de Hugo le 18/12 : même règle que la
-- PWA, le titulaire doit être présent (contrat en cours) ou avoir l'accès externe
-- (_acces_applis). Seule la ligne du contrôle du jeton change.

CREATE OR REPLACE FUNCTION public.widget_rh(p_jeton text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE
  v_tz    text := 'Europe/Paris';
  v_today date := (now() AT TIME ZONE v_tz)::date;
  v_id    bigint;
  v_res   jsonb;
BEGIN
  SELECT j.id INTO v_id
  FROM public.widget_jetons j JOIN public.employes e ON e.id = j.employe_id
  WHERE j.jeton_hash = encode(extensions.digest(coalesce(p_jeton, ''), 'sha256'), 'hex')
    AND j.revoque_le IS NULL AND e.is_rh_admin AND public._acces_applis(e);
  IF v_id IS NULL THEN
    RAISE EXCEPTION 'Jeton du widget inconnu ou révoqué' USING ERRCODE = '42501';
  END IF;
  UPDATE public.widget_jetons SET dernier_usage = now() WHERE id = v_id;

  WITH eff AS (
    SELECT e.id, e.prenom, e.nom FROM public.employes e
    WHERE e.actif = true AND e.supprime = false
      AND (e.date_sortie IS NULL OR e.date_sortie >= v_today)
  ), jour AS (
    SELECT p.employe_id, p.type, p.horodatage FROM public.pointages p
    WHERE p.valide = true AND p.type IN ('ENTREE', 'SORTIE')
      AND (p.horodatage AT TIME ZONE v_tz)::date = v_today
      AND p.employe_id IN (SELECT id FROM eff)
  ), etat AS (
    SELECT eff.id,
           (SELECT j.type FROM jour j WHERE j.employe_id = eff.id ORDER BY j.horodatage DESC LIMIT 1) AS dernier,
           EXISTS (SELECT 1 FROM public.conges c WHERE c.employe_id = eff.id
                   AND v_today BETWEEN c.date_debut AND c.date_fin) AS absent
    FROM eff
  )
  SELECT jsonb_build_object(
    'maj',       to_char(now() AT TIME ZONE v_tz, 'HH24:MI'),
    'jour',      v_today,
    'ouvre',     extract(isodow FROM v_today) < 6
                 AND NOT EXISTS (SELECT 1 FROM public.jours_feries f WHERE f.date = v_today),
    'effectif',  (SELECT count(*) FROM etat),
    'presents',  (SELECT count(*) FROM etat WHERE dernier = 'ENTREE'),
    'partis',    (SELECT count(*) FROM etat WHERE dernier = 'SORTIE'),
    'absents',   (SELECT count(*) FROM etat WHERE dernier IS NULL AND absent),
    'pas_pointe',(SELECT count(*) FROM etat WHERE dernier IS NULL AND NOT absent),
    'badgeages', (SELECT count(*) FROM jour),
    'derniers',  coalesce((SELECT jsonb_agg(x ORDER BY x->>'t' DESC) FROM (
                    SELECT jsonb_build_object(
                      't', to_char(j.horodatage AT TIME ZONE v_tz, 'HH24:MI'),
                      'type', j.type,
                      'nom', eff.prenom || ' ' || left(eff.nom, 1) || '.') AS x
                    FROM jour j JOIN eff ON eff.id = j.employe_id
                    ORDER BY j.horodatage DESC LIMIT 4) s), '[]'::jsonb)
  ) INTO v_res;
  RETURN v_res;
END $function$;
