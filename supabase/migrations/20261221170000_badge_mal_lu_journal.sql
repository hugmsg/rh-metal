-- Audit N14 (2026-12-21, accord de Hugo) : badges « bippés mais pas enregistrés ».
-- 1. kiosque_lecture_ratee : le kiosque note au journal RH un badge mal lu (rafale du lecteur incomplète), avec le
--    nombre de caractères reçus et les écarts mesurés. Au plus 30 traces par heure (pas d'inondation du journal).
-- 2. pointer_par_badge : le refus « déjà badgé il y a moins de 2 minutes » est noté au journal (avant : aucune trace).

CREATE OR REPLACE FUNCTION public.kiosque_lecture_ratee(p_detail text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM _exiger_kiosque_ou_admin_rh();
  IF (SELECT count(*) FROM rh_journal WHERE action = 'Badge mal lu au kiosque' AND at > now() - interval '1 hour') >= 30 THEN
    RETURN jsonb_build_object('ok', true, 'note', false);
  END IF;
  PERFORM _journal(NULL, 'Badge mal lu au kiosque', left(coalesce(p_detail, ''), 300));
  RETURN jsonb_build_object('ok', true, 'note', true);
END;
$function$;

REVOKE ALL ON FUNCTION public.kiosque_lecture_ratee(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.kiosque_lecture_ratee(text) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.pointer_par_badge(p_uid text, p_ref uuid, p_horodatage timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_h      timestamptz := coalesce(p_horodatage, now());
  v_jour   date := (coalesce(p_horodatage, now()) AT TIME ZONE 'Europe/Paris')::date;
  v_quand  text := to_char(coalesce(p_horodatage, now()) AT TIME ZONE 'Europe/Paris', 'DD/MM HH24:MI');
  v_emp    employes%ROWTYPE;
  v_deja   pointages%ROWTYPE;
  v_type   text;
BEGIN
  PERFORM _exiger_kiosque_ou_admin_rh();
  IF p_ref IS NULL OR trim(coalesce(p_uid, '')) = '' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Badge illisible.');
  END IF;

  SELECT * INTO v_emp FROM employes
  WHERE actif = true AND supprime = false
    AND (date_sortie IS NULL OR date_sortie >= v_jour)
    AND nfc_uid = p_uid
  LIMIT 1;
  IF NOT FOUND THEN
    INSERT INTO badges_inconnus (uid, vu_le) VALUES (left(trim(p_uid), 64), now())
      ON CONFLICT (uid) DO UPDATE SET vu_le = excluded.vu_le;
    DELETE FROM badges_inconnus WHERE vu_le < now() - interval '1 day';
    IF p_horodatage IS NOT NULL THEN
      PERFORM _journal(NULL, 'Badge hors connexion non enregistré — ' || v_quand, 'Badge non reconnu');
    END IF;
    RETURN jsonb_build_object('ok', false, 'message', 'Badge non reconnu.');
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext(v_emp.id::text));

  SELECT * INTO v_deja FROM pointages WHERE id = p_ref;
  IF FOUND THEN
    RETURN jsonb_build_object('ok', true, 'type', v_deja.type, 'id', v_emp.id, 'nom', v_emp.nom, 'prenom', v_emp.prenom);
  END IF;

  IF p_horodatage IS NOT NULL THEN
    IF p_horodatage > now() + interval '2 minutes' OR p_horodatage < now() - interval '7 days' THEN
      PERFORM _journal(v_emp.id, 'Badge hors connexion non enregistré — ' || v_quand, 'Heure impossible');
      RETURN jsonb_build_object('ok', false, 'message', 'Heure impossible.');
    END IF;
    IF _semaine_est_verrouillee(v_emp.id, v_jour) THEN
      PERFORM _journal(v_emp.id, 'Badge hors connexion non enregistré — ' || v_quand, 'Semaine verrouillée');
      RETURN jsonb_build_object('ok', false, 'message', 'Semaine verrouillée.');
    END IF;
  END IF;

  IF EXISTS (SELECT 1 FROM pointages WHERE employe_id = v_emp.id AND valide
             AND horodatage > v_h - interval '2 minutes' AND horodatage < v_h + interval '2 minutes') THEN
    -- Audit N14 (2026-12-21) : le refus est noté au journal RH (avant : aucune trace)
    PERFORM _journal(v_emp.id, 'Badge refusé : déjà badgé il y a moins de 2 minutes — ' || v_quand, 'Double badge');
    RETURN jsonb_build_object('ok', false, 'message', 'Déjà badgé il y a moins de 2 minutes.');
  END IF;

  -- Entrée ou sortie : d'après le dernier pointage de ce jour-là AVANT ce badge.
  SELECT type INTO v_type FROM pointages
  WHERE employe_id = v_emp.id AND valide
    AND (horodatage AT TIME ZONE 'Europe/Paris')::date = v_jour AND horodatage < v_h
  ORDER BY horodatage DESC LIMIT 1;
  v_type := CASE WHEN v_type IS NULL OR v_type = 'SORTIE' THEN 'ENTREE' ELSE 'SORTIE' END;

  INSERT INTO pointages (id, employe_id, type, horodatage, source)
  VALUES (p_ref, v_emp.id, v_type, v_h, CASE WHEN p_horodatage IS NULL THEN 'nfc' ELSE 'nfc_differe' END);
  RETURN jsonb_build_object('ok', true, 'type', v_type, 'id', v_emp.id, 'nom', v_emp.nom, 'prenom', v_emp.prenom);
END;
$function$;
