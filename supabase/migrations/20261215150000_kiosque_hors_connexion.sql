-- 2026-12-15 : mode hors connexion du kiosque. Quand internet est coupé, la page garde les
-- badges avec leur heure et les envoie au retour : origine « nfc_differe » (repérable dans
-- rh-metal). p_ref = identifiant choisi par le kiosque et repris comme id du pointage : un
-- même badge renvoyé plusieurs fois (réponse perdue) n'est enregistré qu'une fois.

ALTER TABLE public.pointages DROP CONSTRAINT pointages_source_check;
ALTER TABLE public.pointages ADD CONSTRAINT pointages_source_check
  CHECK (source = ANY (ARRAY['kiosque'::text, 'nfc'::text, 'admin'::text, 'auto'::text, 'nfc_differe'::text]));

-- Heure du serveur : l'horloge du Raspberry n'est pas fiable après un redémarrage sans internet.
CREATE OR REPLACE FUNCTION public.kiosque_heure()
RETURNS timestamptz
LANGUAGE sql
VOLATILE
SET search_path TO 'public'
AS $$ SELECT clock_timestamp(); $$;
REVOKE ALL ON FUNCTION public.kiosque_heure() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.kiosque_heure() TO authenticated, service_role;

-- Remplace pointer_par_nfc pour le kiosque (celle-ci reste pour les pages pas encore rechargées).
-- p_horodatage null = badge en direct (heure du serveur). Réponse ok:false = refus définitif,
-- le kiosque ne renvoie pas ; un refus hors connexion laisse une trace au journal RH.
CREATE OR REPLACE FUNCTION public.pointer_par_badge(p_uid text, p_ref uuid, p_horodatage timestamptz DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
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
             AND horodatage > v_h - interval '5 seconds' AND horodatage < v_h + interval '5 seconds') THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Pointage déjà pris en compte.');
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
$$;
REVOKE ALL ON FUNCTION public.pointer_par_badge(text, uuid, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.pointer_par_badge(text, uuid, timestamptz) TO authenticated, service_role;
