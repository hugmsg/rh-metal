-- Widget iPhone (Scriptable), 2026-12-09.
-- Le widget n'a pas de session Supabase : il présente un jeton créé par un admin RH dans
-- Paramètres (affiché une seule fois, seul son sha256 est gardé). widget_rh(p_jeton) ne renvoie
-- que les chiffres du jour et les 4 derniers badgeages — aucune donnée de paie ni coordonnée.
-- Un jeton par admin ; en créer un nouveau révoque l'ancien ; il cesse de marcher si l'admin
-- perd son droit ou part à la corbeille.

CREATE TABLE IF NOT EXISTS public.widget_jetons (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  employe_id    uuid NOT NULL REFERENCES public.employes(id) ON DELETE CASCADE,
  jeton_hash    text NOT NULL UNIQUE,
  cree_le       timestamptz NOT NULL DEFAULT now(),
  dernier_usage timestamptz,
  revoque_le    timestamptz
);
ALTER TABLE public.widget_jetons ENABLE ROW LEVEL SECURITY;  -- aucune policy : RPC seulement
REVOKE ALL ON public.widget_jetons FROM anon, authenticated;

CREATE OR REPLACE FUNCTION public.creer_jeton_widget()
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions AS $$
DECLARE
  v_emp uuid;
  v_jeton text := encode(extensions.gen_random_bytes(24), 'hex');
BEGIN
  PERFORM public._exiger_admin_rh();
  SELECT id INTO v_emp FROM public.employes WHERE auth_user_id = auth.uid();
  UPDATE public.widget_jetons SET revoque_le = now() WHERE employe_id = v_emp AND revoque_le IS NULL;
  INSERT INTO public.widget_jetons (employe_id, jeton_hash)
  VALUES (v_emp, encode(extensions.digest(v_jeton, 'sha256'), 'hex'));
  PERFORM public._journal(v_emp, 'widget_jeton_cree', 'Jeton du widget iPhone créé (ancien révoqué)');
  RETURN v_jeton;
END $$;

CREATE OR REPLACE FUNCTION public.revoquer_jeton_widget()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_emp uuid;
BEGIN
  PERFORM public._exiger_admin_rh();
  SELECT id INTO v_emp FROM public.employes WHERE auth_user_id = auth.uid();
  UPDATE public.widget_jetons SET revoque_le = now() WHERE employe_id = v_emp AND revoque_le IS NULL;
  PERFORM public._journal(v_emp, 'widget_jeton_revoque', 'Jeton du widget iPhone révoqué');
END $$;

CREATE OR REPLACE FUNCTION public.etat_jeton_widget()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public._exiger_admin_rh();
  RETURN (SELECT jsonb_build_object('actif', true, 'cree_le', j.cree_le, 'dernier_usage', j.dernier_usage)
          FROM public.widget_jetons j JOIN public.employes e ON e.id = j.employe_id
          WHERE e.auth_user_id = auth.uid() AND j.revoque_le IS NULL
          ORDER BY j.cree_le DESC LIMIT 1);
END $$;

CREATE OR REPLACE FUNCTION public.widget_rh(p_jeton text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions AS $$
DECLARE
  v_tz    text := 'Europe/Paris';
  v_today date := (now() AT TIME ZONE v_tz)::date;
  v_id    bigint;
  v_res   jsonb;
BEGIN
  SELECT j.id INTO v_id
  FROM public.widget_jetons j JOIN public.employes e ON e.id = j.employe_id
  WHERE j.jeton_hash = encode(extensions.digest(coalesce(p_jeton, ''), 'sha256'), 'hex')
    AND j.revoque_le IS NULL AND e.is_rh_admin AND e.supprime = false;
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
END $$;

REVOKE ALL ON FUNCTION public.creer_jeton_widget(), public.revoquer_jeton_widget(),
  public.etat_jeton_widget(), public.widget_rh(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.creer_jeton_widget(), public.revoquer_jeton_widget(),
  public.etat_jeton_widget() TO authenticated;
GRANT EXECUTE ON FUNCTION public.widget_rh(text) TO anon, authenticated;
