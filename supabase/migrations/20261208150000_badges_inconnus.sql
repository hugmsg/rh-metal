-- 2026-12-08 (demande de Hugo) : associer un badge depuis un PC alors que le lecteur est branché sur la pointeuse.
-- Le kiosque garde la trace du dernier badge non reconnu ; la fenêtre « Associer un badge » de rh-metal
-- le récupère pendant ses 30 s d'écoute (en plus du lecteur branché sur le poste, s'il y en a un).

CREATE TABLE IF NOT EXISTS public.badges_inconnus (
  uid    text PRIMARY KEY,
  vu_le  timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.badges_inconnus ENABLE ROW LEVEL SECURITY;   -- aucune policy : accès par les fonctions seulement
REVOKE ALL ON public.badges_inconnus FROM anon, authenticated;

CREATE OR REPLACE FUNCTION public.pointer_par_nfc(p_uid text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE
  v_employe employes%ROWTYPE;
  v_res     jsonb;
BEGIN
  PERFORM _exiger_kiosque_ou_admin_rh();

  IF trim(coalesce(p_uid, '')) = '' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Badge illisible.');
  END IF;

  SELECT * INTO v_employe
  FROM employes
  WHERE actif = true
    AND supprime = false
    AND (date_sortie IS NULL OR date_sortie >= current_date)
    AND nfc_uid = p_uid
  LIMIT 1;
  IF NOT FOUND THEN
    -- Gardé pour l'association depuis rh-metal (badges_inconnus, 2026-12-08)
    INSERT INTO badges_inconnus (uid, vu_le) VALUES (left(trim(p_uid), 64), now())
      ON CONFLICT (uid) DO UPDATE SET vu_le = excluded.vu_le;
    DELETE FROM badges_inconnus WHERE vu_le < now() - interval '1 day';
    RETURN jsonb_build_object('ok', false, 'message', 'Badge non reconnu.');
  END IF;

  v_res := _pointer_auto(v_employe.id, 'nfc');
  IF NOT (v_res ->> 'ok')::boolean THEN
    RETURN v_res;
  END IF;
  RETURN v_res || jsonb_build_object('id', v_employe.id, 'nom', v_employe.nom, 'prenom', v_employe.prenom);
END;
$function$;

-- Dernier badge non reconnu passé sur la pointeuse (admins RH). « maintenant » = heure du serveur,
-- la page compare vu_le à ce qu'elle a lu au début de l'écoute (pas d'écart d'horloge du PC).
CREATE OR REPLACE FUNCTION public.dernier_badge_inconnu()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE r badges_inconnus%ROWTYPE;
BEGIN
  PERFORM public._exiger_admin_rh();
  SELECT * INTO r FROM badges_inconnus ORDER BY vu_le DESC LIMIT 1;
  RETURN jsonb_build_object('uid', r.uid, 'vu_le', r.vu_le, 'maintenant', now());
END;
$function$;

CREATE OR REPLACE FUNCTION public.associer_badge_nfc(p_employe_id uuid, p_uid text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
BEGIN
  PERFORM public._exiger_admin_rh();
  IF trim(coalesce(p_uid, '')) = '' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'UID vide.');
  END IF;

  IF EXISTS (SELECT 1 FROM employes WHERE nfc_uid = p_uid AND id <> p_employe_id) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Ce badge est déjà associé à un autre salarié.');
  END IF;

  UPDATE employes SET nfc_uid = p_uid, updated_at = now() WHERE id = p_employe_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Salarié introuvable.');
  END IF;

  DELETE FROM badges_inconnus WHERE uid = p_uid;
  RETURN jsonb_build_object('ok', true);
END;
$function$;

REVOKE ALL ON FUNCTION public.dernier_badge_inconnu() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dernier_badge_inconnu() TO authenticated, service_role;
