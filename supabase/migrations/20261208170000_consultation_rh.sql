-- 2026-12-08 (demande de Hugo) : niveau « Consultation RH » (non admin).
-- Voit tout Temps & absences (présents, pointages, heures, heures sup, congés, soldes) et peut saisir /
-- modifier / supprimer des congés. Ne voit AUCUN salaire : la liste des salariés passe par
-- get_employes_suivi_rh() (sans taux, classe, coordonnées, notes) et le journal RH reste aux admins.
-- Donné / retiré par un admin RH (definir_lecteur_rh, motif obligatoire, journalisé).

ALTER TABLE public.employes ADD COLUMN IF NOT EXISTS is_rh_lecteur boolean NOT NULL DEFAULT false;

-- Admin RH, ou Consultation RH encore dans l'effectif (ou accès externe).
CREATE OR REPLACE FUNCTION public._est_suivi_rh()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT auth.uid() IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.employes
    WHERE auth_user_id = auth.uid() AND supprime = false
      AND (is_rh_admin OR (is_rh_lecteur AND (acces_externe OR date_sortie IS NULL OR date_sortie >= (now() AT TIME ZONE 'Europe/Paris')::date))));
$function$;

CREATE OR REPLACE FUNCTION public._exiger_suivi_rh()
 RETURNS void
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT public._est_suivi_rh() THEN
    RAISE EXCEPTION 'Accès réservé au suivi RH' USING ERRCODE = '42501';
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public._est_suivi_rh() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._est_suivi_rh() TO authenticated, service_role;
REVOKE ALL ON FUNCTION public._exiger_suivi_rh() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._exiger_suivi_rh() TO service_role;

-- Lecture des tables de Temps & absences (le temps réel suit ces mêmes règles).
ALTER POLICY cp_ajustements_select     ON public.cp_ajustements     USING (public._est_suivi_rh());
ALTER POLICY heures_corrections_select ON public.heures_corrections USING (public._est_suivi_rh());
ALTER POLICY jours_statut_select       ON public.jours_statut       USING (public._est_suivi_rh());
ALTER POLICY mois_clotures_select      ON public.mois_clotures      USING (public._est_suivi_rh());
ALTER POLICY pointages_select          ON public.pointages          USING (public._est_suivi_rh());
ALTER POLICY rh_parametres_temps_select ON public.rh_parametres_temps USING (public._est_suivi_rh());
ALTER POLICY semaines_validees_select  ON public.semaines_validees  USING (public._est_suivi_rh());
ALTER POLICY heures_journalieres_select ON public.heures_journalieres
  USING (public._est_suivi_rh() OR (public._est_kiosque() AND (date = ((now() AT TIME ZONE 'Europe/Paris'::text))::date)));

-- Pointages et congés lisibles, congés modifiables : seule la vérification d'accès change.
DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['public.get_conges_rh()', 'public.get_pointages_periode_rh(date,date)',
                           'public.upsert_conge_rh(uuid,uuid,text,date,date,numeric,text,text,text)',
                           'public.supprimer_conge_rh(uuid,text)'] LOOP
    EXECUTE replace(pg_get_functiondef(f::regprocedure), 'public._exiger_admin_rh()', 'public._exiger_suivi_rh()');
  END LOOP;
END $$;

-- Liste des salariés pour la Consultation RH : rien sur la paie.
CREATE OR REPLACE FUNCTION public.get_employes_suivi_rh()
 RETURNS TABLE(id uuid, nom text, prenom text, heures_semaine numeric, heures_sup_semaine numeric, date_entree date, date_sortie date, type_contrat text, poste text, has_badge boolean, acces_externe boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM public._exiger_suivi_rh();
  RETURN QUERY
    SELECT e.id, e.nom, e.prenom, e.heures_semaine, e.heures_sup_semaine, e.date_entree, e.date_sortie,
           e.type_contrat, e.poste, e.nfc_uid IS NOT NULL, e.acces_externe
    FROM public.employes e
    WHERE e.supprime = false AND e.classe_num IS NOT NULL
    ORDER BY e.nom, e.prenom;
END;
$function$;
REVOKE ALL ON FUNCTION public.get_employes_suivi_rh() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_employes_suivi_rh() TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_mon_role_rh()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE
  v_employe record;
BEGIN
  SELECT id, nom, prenom, is_rh_admin, is_rh_lecteur, date_entree, date_sortie INTO v_employe
  FROM employes WHERE auth_user_id = auth.uid() AND supprime = false;

  IF v_employe.id IS NULL THEN
    RETURN jsonb_build_object('ok', false);
  END IF;

  RETURN jsonb_build_object('ok', true, 'employe_id', v_employe.id, 'nom', v_employe.nom,
    'prenom', v_employe.prenom, 'is_rh_admin', v_employe.is_rh_admin, 'date_entree', v_employe.date_entree,
    'is_rh_lecteur', NOT v_employe.is_rh_admin AND public._est_suivi_rh());
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_admins_rh()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
BEGIN
  PERFORM public._exiger_admin_rh();
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
             'id', e.id, 'nom', e.nom, 'prenom', e.prenom, 'is_rh_admin', e.is_rh_admin,
             'is_rh_lecteur', e.is_rh_lecteur,
             'compte', e.auth_user_id IS NOT NULL, 'moi', e.auth_user_id = auth.uid(),
             'date_sortie', e.date_sortie)
           ORDER BY e.is_rh_admin DESC, e.nom, e.prenom)
    FROM public.employes e
    WHERE e.supprime = false AND (e.is_rh_admin OR e.is_rh_lecteur OR e.auth_user_id IS NOT NULL)), '[]'::jsonb);
END;
$function$;

CREATE OR REPLACE FUNCTION public.definir_lecteur_rh(p_employe_id uuid, p_lecteur boolean, p_motif text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE e record;
BEGIN
  PERFORM public._exiger_admin_rh();
  IF coalesce(trim(p_motif), '') = '' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Le motif est obligatoire.');
  END IF;
  SELECT id, prenom, nom, is_rh_admin, is_rh_lecteur, auth_user_id, supprime INTO e FROM public.employes WHERE id = p_employe_id FOR UPDATE;
  IF e.id IS NULL OR e.supprime THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Salarié introuvable.');
  END IF;
  IF e.is_rh_lecteur = p_lecteur THEN
    RETURN jsonb_build_object('ok', false, 'message', CASE WHEN p_lecteur THEN 'A déjà l''accès Consultation RH.' ELSE 'N''a pas l''accès Consultation RH.' END);
  END IF;
  IF p_lecteur AND e.is_rh_admin THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Déjà administrateur RH : il voit déjà tout.');
  END IF;
  IF p_lecteur AND e.auth_user_id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Pas de compte de connexion : active d''abord l''accès portail dans sa fiche.');
  END IF;
  PERFORM public._journal(p_employe_id,
    CASE WHEN p_lecteur THEN 'Accès Consultation RH accordé à ' ELSE 'Accès Consultation RH retiré à ' END || e.prenom || ' ' || e.nom, p_motif);
  UPDATE public.employes SET is_rh_lecteur = p_lecteur, updated_at = now() WHERE id = p_employe_id;
  RETURN jsonb_build_object('ok', true);
END;
$function$;
REVOKE ALL ON FUNCTION public.definir_lecteur_rh(uuid, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.definir_lecteur_rh(uuid, boolean, text) TO authenticated, service_role;
