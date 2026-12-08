-- 2026-12-08 (décision de Hugo) : la Consultation RH passe par un compte PRO, distinct du portail perso.
-- Une même personne a donc deux comptes de connexion sur rh-metal :
--   auth_user_id        (e-mail perso)  → son portail salarié (ses heures, ses congés), ou l'app complète si admin RH ;
--   auth_user_id_suivi  (e-mail pro)    → la Consultation RH (Temps & absences de l'atelier), si is_rh_lecteur.
-- Le compte pro est créé par l'Edge Function activer-suivi-rh (invitation sur email_pro), puis
-- l'accès est donné par definir_lecteur_rh (journalisé). Retirer l'accès laisse le compte pro sans droit.

ALTER TABLE public.employes ADD COLUMN IF NOT EXISTS auth_user_id_suivi uuid;
ALTER TABLE public.employes ADD COLUMN IF NOT EXISTS email_pro text;
ALTER TABLE public.employes ADD CONSTRAINT employes_auth_user_id_suivi_key UNIQUE (auth_user_id_suivi);

-- Admin RH (compte perso), ou Consultation RH (compte pro) encore dans l'effectif ou accès externe.
CREATE OR REPLACE FUNCTION public._est_suivi_rh()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT auth.uid() IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.employes
    WHERE supprime = false
      AND ((auth_user_id = auth.uid() AND is_rh_admin)
        OR (auth_user_id_suivi = auth.uid() AND is_rh_lecteur
            AND (acces_externe OR date_sortie IS NULL OR date_sortie >= (now() AT TIME ZONE 'Europe/Paris')::date))));
$function$;

-- Auteur des lignes du journal : le compte pro signe aussi du prénom.
CREATE OR REPLACE FUNCTION public._auteur_rh()
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce((SELECT prenom FROM public.employes WHERE auth_user_id = auth.uid() OR auth_user_id_suivi = auth.uid() LIMIT 1), 'admin');
$function$;

-- Le compte pro est reconnu en premier : il n'ouvre jamais le portail perso.
CREATE OR REPLACE FUNCTION public.get_mon_role_rh()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE
  v_employe record;
BEGIN
  SELECT id, nom, prenom, date_entree INTO v_employe
  FROM employes WHERE auth_user_id_suivi = auth.uid() AND supprime = false;
  IF v_employe.id IS NOT NULL THEN
    IF NOT public._est_suivi_rh() THEN
      RETURN jsonb_build_object('ok', false);
    END IF;
    RETURN jsonb_build_object('ok', true, 'employe_id', v_employe.id, 'nom', v_employe.nom,
      'prenom', v_employe.prenom, 'is_rh_admin', false, 'date_entree', v_employe.date_entree,
      'is_rh_lecteur', true, 'compte', 'pro');
  END IF;

  SELECT id, nom, prenom, is_rh_admin, date_entree INTO v_employe
  FROM employes WHERE auth_user_id = auth.uid() AND supprime = false;

  IF v_employe.id IS NULL THEN
    RETURN jsonb_build_object('ok', false);
  END IF;

  RETURN jsonb_build_object('ok', true, 'employe_id', v_employe.id, 'nom', v_employe.nom,
    'prenom', v_employe.prenom, 'is_rh_admin', v_employe.is_rh_admin, 'date_entree', v_employe.date_entree,
    'is_rh_lecteur', false, 'compte', 'perso');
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
             'compte_pro', e.auth_user_id_suivi IS NOT NULL, 'email_pro', e.email_pro,
             'date_sortie', e.date_sortie)
           ORDER BY e.is_rh_admin DESC, e.nom, e.prenom)
    FROM public.employes e
    WHERE e.supprime = false AND (e.is_rh_admin OR e.is_rh_lecteur OR e.auth_user_id IS NOT NULL OR e.auth_user_id_suivi IS NOT NULL)), '[]'::jsonb);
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
  SELECT id, prenom, nom, is_rh_lecteur, auth_user_id_suivi, email_pro, supprime INTO e FROM public.employes WHERE id = p_employe_id FOR UPDATE;
  IF e.id IS NULL OR e.supprime THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Salarié introuvable.');
  END IF;
  IF e.is_rh_lecteur = p_lecteur THEN
    RETURN jsonb_build_object('ok', false, 'message', CASE WHEN p_lecteur THEN 'A déjà l''accès Consultation RH.' ELSE 'N''a pas l''accès Consultation RH.' END);
  END IF;
  IF p_lecteur AND e.auth_user_id_suivi IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Pas encore de compte pro : il est créé avec l''e-mail pro au moment de donner l''accès.');
  END IF;
  PERFORM public._journal(p_employe_id,
    CASE WHEN p_lecteur THEN 'Accès Consultation RH accordé à ' || e.prenom || ' ' || e.nom || ' (compte pro ' || coalesce(e.email_pro, '?') || ')'
         ELSE 'Accès Consultation RH retiré à ' || e.prenom || ' ' || e.nom END, p_motif);
  UPDATE public.employes SET is_rh_lecteur = p_lecteur, updated_at = now() WHERE id = p_employe_id;
  RETURN jsonb_build_object('ok', true);
END;
$function$;
