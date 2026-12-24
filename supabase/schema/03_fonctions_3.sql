CREATE OR REPLACE FUNCTION public.kiosque_heure()
 RETURNS timestamp with time zone
 LANGUAGE sql
 SET search_path TO 'public'
AS $function$ SELECT clock_timestamp(); $function$;

CREATE OR REPLACE FUNCTION public.kiosque_liste_jour()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_tz    text := 'Europe/Paris';
  v_today date := (now() AT TIME ZONE v_tz)::date;
BEGIN
  PERFORM _exiger_kiosque_ou_admin_rh();
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
             'id',      e.id,
             'prenom',  e.prenom,
             'nom',     e.nom,
             'statut',  CASE WHEN d.dernier IS NULL THEN 'absent'
                             WHEN d.dernier = 'SORTIE' THEN 'parti' ELSE 'present' END,
             'arrivee', d.arrivee,
             'depart',  CASE WHEN d.dernier = 'SORTIE' THEN d.dernier_ts END)
           ORDER BY e.prenom, e.nom)
    FROM employes e
    LEFT JOIN LATERAL (
      SELECT (array_agg(p.type ORDER BY p.horodatage DESC))[1]       AS dernier,
             max(p.horodatage)                                       AS dernier_ts,
             min(p.horodatage) FILTER (WHERE p.type = 'ENTREE')      AS arrivee
      FROM pointages p
      WHERE p.employe_id = e.id
        AND p.valide = true
        AND (p.horodatage AT TIME ZONE v_tz)::date = v_today
    ) d ON true
    WHERE e.actif = true
      AND e.supprime = false
      AND (e.date_sortie IS NULL OR e.date_sortie >= current_date)
  ), '[]'::jsonb);
END;
$function$;

CREATE OR REPLACE FUNCTION public.kiosque_signal()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT public._est_kiosque() THEN
    RAISE EXCEPTION 'Réservé au kiosque de pointage' USING ERRCODE = '42501';
  END IF;
  INSERT INTO kiosque_etat (id, vu_le) VALUES (1, now())
  ON CONFLICT (id) DO UPDATE SET vu_le = now();
END;
$function$;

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

CREATE OR REPLACE FUNCTION public.kiosque_surveillance()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT jsonb_build_object(
    'vu_le',   (SELECT vu_le FROM kiosque_etat WHERE id = 1),
    'silence', (SELECT floor(extract(epoch FROM now() - vu_le) / 60)::int FROM kiosque_etat WHERE id = 1));
$function$;

CREATE OR REPLACE FUNCTION public.lier_remplacement_voyage(p_annulee text, p_remplacante text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF coalesce(trim(p_annulee), '') = '' OR coalesce(trim(p_remplacante), '') = '' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'numéros requis');
  END IF;
  IF p_annulee = p_remplacante THEN
    RETURN jsonb_build_object('ok', false, 'message', 'une LV ne peut pas se remplacer elle-même');
  END IF;
  UPDATE voyages_annules SET remplacee_par = p_remplacante
   WHERE numero_lv = p_annulee AND remplacee_par IS NULL;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'message', 'LV annulée introuvable ou déjà remplacée');
  END IF;
  RETURN jsonb_build_object('ok', true);
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('ok', false, 'message', sqlerrm);
END;
$function$;

CREATE OR REPLACE FUNCTION public.lire_historique_voyages(p_secret text, p_limit integer DEFAULT 50)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  result jsonb;
  expected text;
BEGIN
  SELECT valeur INTO expected FROM config_interne WHERE cle = 'historique_secret';
  IF expected IS NULL OR p_secret IS DISTINCT FROM expected THEN
    RETURN jsonb_build_object('ok', false, 'message', 'secret invalide');
  END IF;

  WITH dispo AS (
    SELECT v.numero_lv, v.type, v.date_creation, v.destination, v.destination_adresse,
           v.poids, v.ml, v.grutage, v.commentaire, v.marchandises_desc, v.livraison_prevue, v.parti, v.parti_le,
           i.doc_annexe, i.commande, i.conducteur, i.immat_moteur, i.immat_semi, i.expediteur, i.convoi, i.pdf_url,
           false AS annulee, NULL::timestamptz AS annulee_le, NULL::text AS annulee_par, NULL::text AS annulation_motif, NULL::text AS remplacee_par,
           v.livraison_type, v.livraison_min, v.livraison_max
    FROM voyages v
    LEFT JOIN voyages_internes i ON i.numero_lv = v.numero_lv
    WHERE v.parti = false
  ),
  recents_partis AS (
    SELECT v.numero_lv, v.type, v.date_creation, v.destination, v.destination_adresse,
           v.poids, v.ml, v.grutage, v.commentaire, v.marchandises_desc, v.livraison_prevue, v.parti, v.parti_le,
           i.doc_annexe, i.commande, i.conducteur, i.immat_moteur, i.immat_semi, i.expediteur, i.convoi, i.pdf_url,
           false AS annulee, NULL::timestamptz AS annulee_le, NULL::text AS annulee_par, NULL::text AS annulation_motif, NULL::text AS remplacee_par,
           v.livraison_type, v.livraison_min, v.livraison_max
    FROM voyages v
    LEFT JOIN voyages_internes i ON i.numero_lv = v.numero_lv
    WHERE v.parti = true
    ORDER BY v.numero_lv::int DESC
    LIMIT GREATEST(1, LEAST(p_limit, 500))
  ),
  annules AS (
    SELECT a.numero_lv, a.type, a.date_creation, a.destination, a.destination_adresse,
           a.poids, a.ml, a.grutage, a.commentaire, a.marchandises_desc, a.livraison_prevue, coalesce(a.parti, false), a.parti_le,
           a.doc_annexe, a.commande, a.conducteur, a.immat_moteur, a.immat_semi, a.expediteur, a.convoi, a.pdf_url,
           true, a.annulee_le, a.annulee_par, a.motif, a.remplacee_par,
           a.livraison_type, a.livraison_min, a.livraison_max
    FROM voyages_annules a
    WHERE a.annulee_le > now() - interval '90 days'
    ORDER BY a.annulee_le DESC
    LIMIT 100
  )
  SELECT jsonb_agg(row_to_json(t) ORDER BY t.numero_lv::int DESC)
  INTO result
  FROM (
    SELECT u.*, (SELECT string_agg(x.numero_lv, ', ' ORDER BY x.numero_lv) FROM voyages_annules x WHERE x.remplacee_par = u.numero_lv) AS remplace
    FROM (SELECT * FROM dispo UNION ALL SELECT * FROM recents_partis UNION ALL SELECT * FROM annules) u
  ) t;

  RETURN jsonb_build_object('ok', true, 'history', COALESCE(result, '[]'::jsonb));
END;
$function$;

CREATE OR REPLACE FUNCTION public.marquer_alerte_contrat_vue_rh(p_employe_id uuid, p_vue boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE
  v_contrat_id uuid;
BEGIN
  PERFORM public._exiger_admin_rh();
  SELECT id INTO v_contrat_id FROM contrats
  WHERE employe_id = p_employe_id
  ORDER BY date_debut DESC, created_at DESC
  LIMIT 1;

  IF v_contrat_id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Aucun contrat trouvé.');
  END IF;

  UPDATE contrats SET alerte_vue = p_vue WHERE id = v_contrat_id;

  RETURN jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.marquer_export_mois(p_mois date, p_fichier text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE m date := date_trunc('month', p_mois)::date;
BEGIN
  PERFORM public._exiger_admin_rh();
  UPDATE public.mois_clotures SET exporte_le = now(), exporte_par = public._auteur_rh(), export_perime = false
  WHERE mois = m AND cloture;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Le mois doit être verrouillé avant l''export.');
  END IF;
  PERFORM public._journal(NULL, 'Export ' || p_fichier || ' téléchargé');
  RETURN jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.marquer_parti(p_numero_lv text, p_parti boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
BEGIN
  UPDATE voyages
  SET parti    = p_parti,
      parti_le = CASE WHEN p_parti THEN now() ELSE NULL END
  WHERE numero_lv = p_numero_lv;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'message', 'numero_lv introuvable : ' || p_numero_lv);
  END IF;

  RETURN jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.modifier_voyage_note(p_numero_lv text, p_commentaire text, p_grutage boolean, p_livraison_prevue date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
BEGIN
  IF p_numero_lv IS NULL OR length(trim(p_numero_lv)) = 0 THEN
    RETURN jsonb_build_object('ok', false, 'message', 'numero_lv manquant');
  END IF;

  UPDATE voyages
  SET commentaire      = NULLIF(p_commentaire, ''),
      grutage          = COALESCE(p_grutage, false),
      livraison_prevue = p_livraison_prevue
  WHERE numero_lv = p_numero_lv;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'message', 'numero_lv introuvable : ' || p_numero_lv);
  END IF;

  RETURN jsonb_build_object('ok', true);
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('ok', false, 'message', sqlerrm);
END;
$function$;

CREATE OR REPLACE FUNCTION public.modules_documents()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT jsonb_build_object(
    'commandes', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'numero', c.numero, 'affaire', c.affaire,
                         'code', c.code_planning, 'pdf', c.pdf, 'statut', c.statut) ORDER BY c.id), '[]'::jsonb)
                    FROM commandes_loxam c
                   WHERE coalesce(btrim(c.code_planning), '') <> '' AND c.pdf ? 'id'),
    'expeditions', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'numero', e.numero, 'bt', e.bt,
                         'modules', e.modules, 'pdf', e.pdf, 'statut', e.statut) ORDER BY e.id), '[]'::jsonb)
                      FROM expeditions_loxam e
                     WHERE e.pdf ? 'id'),
    'ot', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'numero', f.numero_ot, 'code', f.code_planning,
                  'statut', f.statut, 'fichiers', f.documents->'fichiers') ORDER BY f.id), '[]'::jsonb)
             FROM ot_fiches f
            WHERE f.numero_ot IS NOT NULL AND jsonb_typeof(f.documents->'fichiers') = 'array'
              AND coalesce(btrim(f.code_planning), '') <> '')
  );
$function$;

CREATE OR REPLACE FUNCTION public.ot_fiche(p_id bigint)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce(_ot_fiche_json(p_id), jsonb_build_object('ok', false, 'message', 'Fiche introuvable'));
$function$;

CREATE OR REPLACE FUNCTION public.ot_fiche_documents(p_id bigint)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT CASE WHEN f.id IS NULL THEN jsonb_build_object('ok', false, 'message', 'Fiche introuvable')
  ELSE _ot_fiche_json(f.id) || jsonb_build_object(
    'lignes', coalesce((SELECT jsonb_agg(to_jsonb(c) || jsonb_build_object(
        'description', coalesce(nullif(c.libelle, ''), fo.intitule, r.description, c.ref),
        'op_code', r.op_code, 'forfait', fo.lettre IS NOT NULL)
        -- ordre de saisie de la fiche (= ordre de la fiche papier), choix de Hugo du 2026-10-29
        ORDER BY c.ordre, c.id)
      FROM _ot_lignes_calcul(f.id) c
      LEFT JOIN ot_forfaits fo ON fo.lettre = c.ref
      LEFT JOIN ot_references r ON r.ref = c.ref AND fo.lettre IS NULL), '[]'::jsonb),
    'fournitures', coalesce((SELECT jsonb_agg(to_jsonb(x)) FROM _ot_fournitures(f.id) x), '[]'::jsonb))
  END
  FROM (SELECT p_id AS id) q LEFT JOIN ot_fiches f ON f.id = q.id;
$function$;

CREATE OR REPLACE FUNCTION public.ot_fiche_documents_noter(p_id bigint, p_documents jsonb)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  UPDATE ot_fiches SET documents = p_documents WHERE id = p_id
  RETURNING jsonb_build_object('ok', true);
$function$;

CREATE OR REPLACE FUNCTION public.ot_fiche_enregistrer(p_id bigint, p_lignes jsonb, p_notes text, p_par text, p_version text, p_admin boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_f ot_fiches;
BEGIN
  SELECT * INTO v_f FROM ot_fiches WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Fiche introuvable');
  END IF;
  IF _stock_iso(v_f.modifie_le) IS DISTINCT FROM p_version THEN
    RETURN jsonb_build_object('ok', false, 'conflit', true,
                              'message', 'La fiche a été modifiée par ailleurs : rechargez-la');
  END IF;
  IF NOT (v_f.statut = 'brouillon' OR (v_f.statut = 'a_valider' AND p_admin)) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Fiche non modifiable (' || v_f.statut || ')');
  END IF;
  IF jsonb_typeof(coalesce(p_lignes, 'null'::jsonb)) <> 'array' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Lignes manquantes');
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_lignes) e
              WHERE coalesce(e->>'bloc', '') NOT IN ('pieces', 'sanitaire', 'diverses', 'travaux')
                 OR coalesce(e->>'origine', 'atelier') NOT IN ('atelier', 'office', 'prevu', 'bureau')
                 OR (e ? 'quantite' AND jsonb_typeof(e->'quantite') NOT IN ('number', 'null'))
                 OR (jsonb_typeof(e->'quantite') = 'number' AND (e->>'quantite')::numeric < 0)
                 OR (btrim(coalesce(e->>'ref', '')) = '' AND btrim(coalesce(e->>'libelle', '')) = '')) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Ligne invalide (bloc, origine, quantité ou réf.)');
  END IF;

  DELETE FROM ot_lignes WHERE fiche_id = p_id;
  INSERT INTO ot_lignes (fiche_id, ordre, bloc, ref, libelle, quantite, unite, occasion,
                         mo_saisi, prix_piece_saisi, origine)
  SELECT p_id, e.n::integer, e.v->>'bloc', nullif(btrim(coalesce(e.v->>'ref', '')), ''),
         btrim(coalesce(e.v->>'libelle', '')),
         CASE WHEN jsonb_typeof(e.v->'quantite') = 'number' THEN (e.v->>'quantite')::numeric END,
         coalesce(nullif(btrim(e.v->>'unite'), ''), 'u'),
         coalesce((e.v->>'occasion')::boolean, false),
         CASE WHEN p_admin AND jsonb_typeof(e.v->'mo_saisi') = 'number' THEN (e.v->>'mo_saisi')::numeric END,
         CASE WHEN p_admin AND jsonb_typeof(e.v->'prix_piece_saisi') = 'number' THEN (e.v->>'prix_piece_saisi')::numeric END,
         coalesce(e.v->>'origine', 'atelier')
    FROM jsonb_array_elements(p_lignes) WITH ORDINALITY AS e(v, n);

  UPDATE ot_fiches
     SET notes = coalesce(p_notes, notes), modifie_le = clock_timestamp(),
         saisi_par = CASE WHEN saisi_par = '' THEN btrim(coalesce(p_par, '')) ELSE saisi_par END
   WHERE id = p_id;
  RETURN _ot_fiche_json(p_id) || jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.ot_fiche_modele(p_id bigint, p_modele text, p_par text, p_version text, p_admin boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_f ot_fiches;
BEGIN
  IF p_modele NOT IN ('module', 'container') THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Modèle inconnu');
  END IF;
  SELECT * INTO v_f FROM ot_fiches WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Fiche introuvable');
  END IF;
  IF _stock_iso(v_f.modifie_le) IS DISTINCT FROM p_version THEN
    RETURN jsonb_build_object('ok', false, 'conflit', true,
                              'message', 'La fiche a été modifiée par ailleurs : rechargez-la');
  END IF;
  IF NOT (v_f.statut = 'brouillon' OR (v_f.statut = 'a_valider' AND p_admin)) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Fiche non modifiable (' || v_f.statut || ')');
  END IF;
  IF v_f.modele = p_modele THEN
    RETURN _ot_fiche_json(p_id) || jsonb_build_object('ok', true);
  END IF;

  -- Lignes d'office de l'ancien modèle restées telles quelles (ou mises à zéro) ; lignes prêtes restées vides.
  IF v_f.modele = 'module' THEN
    DELETE FROM ot_lignes WHERE fiche_id = p_id AND origine = 'office' AND mo_saisi IS NULL
       AND ref IN ('E', 'SON-0074', 'SON-0072') AND (quantite IS NULL OR quantite IN (0, 1));
    DELETE FROM ot_lignes WHERE fiche_id = p_id AND bloc = 'travaux' AND quantite IS NULL
       AND ref IN ('SON-0101', 'SON-0102');
  ELSE
    DELETE FROM ot_lignes WHERE fiche_id = p_id AND origine = 'office' AND mo_saisi IS NULL
       AND ((ref IN ('L', 'P') AND (quantite IS NULL OR quantite IN (0, 1)))
         OR (ref = '600' AND (quantite IS NULL OR quantite IN (0, 2))));
  END IF;

  PERFORM _ot_fiche_office(p_id, p_modele);
  IF p_modele = 'container' THEN
    PERFORM _ot_container_convertir(p_id);
  END IF;

  UPDATE ot_fiches SET modele = p_modele, modifie_le = clock_timestamp() WHERE id = p_id;
  RETURN _ot_fiche_json(p_id) || jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.ot_fiche_etabli(p_id bigint, p_etabli jsonb, p_notes text, p_par text, p_version text, p_admin boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_f      ot_fiches;
  v_faits  jsonb;
  v_ajouts jsonb;
BEGIN
  SELECT * INTO v_f FROM ot_fiches WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'message', 'Fiche introuvable'); END IF;
  IF v_f.modele <> 'etabli' THEN RETURN jsonb_build_object('ok', false, 'message', 'Ce n''est pas une fiche établi'); END IF;
  IF _stock_iso(v_f.modifie_le) IS DISTINCT FROM p_version THEN
    RETURN jsonb_build_object('ok', false, 'conflit', true, 'message', 'La fiche a été modifiée par ailleurs : rechargez-la');
  END IF;
  IF NOT (v_f.statut = 'brouillon' OR (v_f.statut = 'a_valider' AND p_admin)) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Fiche non modifiable (' || v_f.statut || ')');
  END IF;

  -- Confirmations : seulement les lettres du devis, valeurs true / false (absente = à confirmer)
  SELECT coalesce(jsonb_object_agg(l->>'lettre', (p_etabli->'faits'->>(l->>'lettre'))::boolean), '{}'::jsonb) INTO v_faits
    FROM chiffrages c, jsonb_array_elements(c.lignes) l
   WHERE c.id = v_f.chiffrage_id AND jsonb_typeof(p_etabli->'faits'->(l->>'lettre')) = 'boolean';
  -- Ajouts : libellé obligatoire, montant ≥ 0 ou vide ; 40 au plus. Le montant est fixé par un administrateur : un
  -- non-administrateur (qui ne le voit pas) garde celui déjà saisi pour le même libellé.
  SELECT coalesce(jsonb_agg(jsonb_build_object('libelle', left(btrim(a->>'libelle'), 200),
                                               'montant', CASE
                                                 WHEN NOT p_admin THEN (SELECT o->'montant' FROM jsonb_array_elements(coalesce(v_f.etabli->'ajouts', '[]'::jsonb)) o
                                                                         WHERE o->>'libelle' = left(btrim(a->>'libelle'), 200) LIMIT 1)
                                                 WHEN jsonb_typeof(a->'montant') = 'number' AND (a->>'montant')::numeric >= 0
                                                   THEN to_jsonb(round((a->>'montant')::numeric, 2)) END) ORDER BY n), '[]'::jsonb) INTO v_ajouts
    FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_etabli->'ajouts') = 'array' THEN p_etabli->'ajouts' ELSE '[]'::jsonb END)
         WITH ORDINALITY AS t(a, n)
   WHERE btrim(coalesce(a->>'libelle', '')) <> '' AND n <= 40;

  UPDATE ot_fiches
     SET etabli = jsonb_build_object('faits', v_faits, 'ajouts', v_ajouts),
         notes = coalesce(p_notes, notes), modifie_le = clock_timestamp(),
         saisi_par = CASE WHEN saisi_par = '' THEN btrim(coalesce(p_par, '')) ELSE saisi_par END
   WHERE id = p_id;
  RETURN _ot_fiche_json(p_id) || jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.ot_fiche_montant(p_id bigint, p_montant numeric, p_raison text, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_f     ot_fiches;
  v_total numeric;
  v_raison text := btrim(coalesce(p_raison, ''));
BEGIN
  SELECT * INTO v_f FROM ot_fiches WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'message', 'Fiche introuvable'); END IF;
  IF v_f.statut NOT IN ('brouillon', 'a_valider') THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Montant modifiable seulement avant la validation (repasser la fiche « à valider »)');
  END IF;
  SELECT c.total_ht INTO v_total FROM chiffrages c
   WHERE c.id = v_f.chiffrage_id AND c.statut = 'commande' AND v_f.modele <> 'etabli';
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Pas de devis accepté pour cette fiche');
  END IF;
  IF p_montant IS NULL THEN
    UPDATE ot_fiches SET montant_force = NULL, modifie_le = clock_timestamp() WHERE id = p_id;
  ELSE
    IF p_montant < 0 THEN RETURN jsonb_build_object('ok', false, 'message', 'Montant négatif'); END IF;
    IF v_raison = '' THEN RETURN jsonb_build_object('ok', false, 'message', 'Raison obligatoire'); END IF;
    UPDATE ot_fiches
       SET montant_force = jsonb_build_object('montant', round(p_montant, 2), 'raison', v_raison,
                                              'par', btrim(coalesce(p_par, '')), 'le', _stock_iso(now()),
                                              'devis', round(v_total, 2)),
           modifie_le = clock_timestamp()
     WHERE id = p_id;
  END IF;
  RETURN _ot_fiche_json(p_id) || jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.ot_fiche_ouvrir(p_code text, p_module jsonb, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_code   text := upper(btrim(coalesce(p_code, '')));
  v_type   text := btrim(coalesce(p_module->>'type_module', ''));
  v_choix  text := lower(btrim(coalesce(p_module->>'modele', '')));
  v_modele text := CASE
    WHEN v_choix IN ('module', 'container', 'etabli') THEN v_choix
    WHEN v_type ~* '^LC' THEN 'container'
    WHEN v_type ~* 'ETABLI' THEN 'etabli'
    ELSE 'module' END;
  v_id     bigint;
  v_devis  bigint;
BEGIN
  IF v_code = '' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Code planning manquant');
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('ot_fiche:' || v_code));

  -- Fiche existante : rouverte telle quelle (le type choisi est ignoré).
  SELECT id INTO v_id FROM ot_fiches
   WHERE code_planning = v_code AND statut IN ('brouillon', 'a_valider', 'validee', 'envoyee')
   ORDER BY (statut = 'envoyee'), cree_le DESC LIMIT 1;
  IF v_id IS NOT NULL THEN
    -- Fiche établi encore sans devis (ouverte avant le chiffrage) : rattachée maintenant si un devis existe
    UPDATE ot_fiches SET chiffrage_id = _ot_etabli_devis(v_code),
                         etabli = coalesce(etabli, '{"faits": {}, "ajouts": []}'::jsonb), modifie_le = clock_timestamp()
     WHERE id = v_id AND modele = 'etabli' AND chiffrage_id IS NULL AND statut IN ('brouillon', 'a_valider')
       AND _ot_etabli_devis(v_code) IS NOT NULL;
    -- Fiche module / container ouverte avant l'acceptation du devis (2026-12-21)
    UPDATE ot_fiches SET chiffrage_id = _ot_module_devis(v_code), modifie_le = clock_timestamp()
     WHERE id = v_id AND modele <> 'etabli' AND chiffrage_id IS NULL AND statut IN ('brouillon', 'a_valider')
       AND _ot_module_devis(v_code) IS NOT NULL;
    RETURN _ot_fiche_json(v_id) || jsonb_build_object('ok', true, 'existante', true);
  END IF;

  IF v_modele = 'etabli' THEN
    v_devis := _ot_etabli_devis(v_code);
  ELSE
    v_devis := _ot_module_devis(v_code);
  END IF;

  INSERT INTO ot_fiches (code_planning, numero_module, agence, type_module, commentaire, saisi_par, modele, chiffrage_id, etabli)
  VALUES (v_code, btrim(coalesce(p_module->>'numero_module', '')), btrim(coalesce(p_module->>'agence', '')),
          v_type, btrim(coalesce(p_module->>'commentaire', '')), btrim(coalesce(p_par, '')), v_modele,
          v_devis, CASE WHEN v_modele = 'etabli' THEN '{"faits": {}, "ajouts": []}'::jsonb END)
  RETURNING id INTO v_id;

  IF v_modele <> 'etabli' THEN
    -- Poses 🔧 déjà enregistrées dans le stock pour ce code planning.
    INSERT INTO ot_lignes (fiche_id, ordre, bloc, ref, libelle, quantite, unite, origine)
    SELECT v_id, (row_number() OVER (ORDER BY min(m.date), m.ref))::integer, 'pieces', m.ref,
           coalesce(nullif(max(r.description), ''), nullif(max(a.description), ''), m.ref),
           sum(m.quantite), 'u', 'atelier'
      FROM stock_mouvements m
      LEFT JOIN ot_references r ON r.ref = m.ref
      LEFT JOIN stock_articles a ON a.ref = m.ref
     WHERE m.type = 'sortie' AND m.note ~ ('^\[Pose ' || v_code || '\]')
     GROUP BY m.ref
    HAVING sum(m.quantite) > 0;

    -- Lignes d'office du modèle (le bureau retire ce qui ne s'applique pas) ; poses converties en forfaits (container).
    PERFORM _ot_fiche_office(v_id, v_modele);
    IF v_modele = 'container' THEN
      PERFORM _ot_container_convertir(v_id);
    END IF;
  END IF;

  RETURN _ot_fiche_json(v_id) || jsonb_build_object('ok', true, 'existante', false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.ot_fiche_statut(p_id bigint, p_statut text, p_par text, p_admin boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_f      ot_fiches;
  v_de     text;
  v_jour   text;
  v_n      integer;
  v_stock  jsonb;
  v_reste  integer;
BEGIN
  SELECT * INTO v_f FROM ot_fiches WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Fiche introuvable');
  END IF;
  v_de := v_f.statut;

  IF NOT ((v_de = 'brouillon' AND p_statut = 'a_valider')
       OR (v_de = 'a_valider' AND p_statut = 'brouillon')
       OR (p_admin AND v_de = 'a_valider' AND p_statut = 'validee')
       OR (p_admin AND v_de = 'validee' AND p_statut IN ('a_valider', 'envoyee'))
       OR (p_admin AND v_de <> 'envoyee' AND v_de <> 'annulee' AND p_statut = 'annulee')) THEN
    RETURN jsonb_build_object('ok', false, 'message',
                              'Passage impossible : ' || v_de || ' → ' || coalesce(p_statut, '?'));
  END IF;

  IF p_statut = 'validee' THEN
    IF v_f.modele = 'etabli' THEN
      IF v_f.chiffrage_id IS NULL THEN
        RETURN jsonb_build_object('ok', false, 'message', 'Fiche établi sans devis : faire le chiffrage d''abord');
      END IF;
      SELECT count(*) INTO v_reste
        FROM chiffrages c, jsonb_array_elements(c.lignes) l
       WHERE c.id = v_f.chiffrage_id AND jsonb_typeof(v_f.etabli->'faits'->(l->>'lettre')) IS DISTINCT FROM 'boolean';
      IF v_reste > 0 THEN
        RETURN jsonb_build_object('ok', false, 'message', v_reste || ' ligne(s) chiffrée(s) à confirmer (fait / non réalisé)');
      END IF;
    ELSE
      IF NOT EXISTS (SELECT 1 FROM ot_lignes WHERE fiche_id = p_id AND coalesce(quantite, 0) > 0) THEN
        RETURN jsonb_build_object('ok', false, 'message', 'Aucune ligne avec quantité');
      END IF;
      UPDATE ot_lignes l SET mo_unitaire = c.mo_unitaire, prix_piece_unitaire = c.prix_piece_unitaire
        FROM _ot_lignes_calcul(p_id) c WHERE c.id = l.id;
    END IF;
    IF v_f.numero_ot IS NULL OR (v_f.numero_ot LIKE 'ESSAI-%' AND _ot_parametre('essai') <> 1) THEN
      PERFORM pg_advisory_xact_lock(hashtext('ot_numero'));
      v_jour := to_char(now() AT TIME ZONE 'Europe/Paris', 'YYMMDD');
      IF _ot_parametre('essai') = 1 THEN
        SELECT coalesce(max(substring(numero_ot FROM '-([0-9]{4})$')::integer), 0) + 1 INTO v_n
          FROM ot_fiches WHERE numero_ot LIKE 'ESSAI-' || left(v_jour, 2) || '____-____';
        v_f.numero_ot := 'ESSAI-' || v_jour || '-' || lpad(v_n::text, 4, '0');
      ELSE
        v_f.numero_ot := v_jour || '-' || lpad(_ot_prochain_numero()::text, 4, '0');
      END IF;
    END IF;
    UPDATE ot_fiches
       SET statut = 'validee', numero_ot = v_f.numero_ot, total_ht = (_ot_totaux(p_id)->>'total')::numeric,
           valide_par = btrim(coalesce(p_par, '')), valide_le = now(), modifie_le = clock_timestamp()
     WHERE id = p_id;
    IF _ot_parametre('essai') <> 1 AND v_f.modele <> 'etabli' THEN
      v_stock := ot_fiche_stock(p_id, p_par);
    END IF;
  ELSIF v_de = 'validee' AND p_statut = 'a_valider' THEN
    UPDATE ot_lignes SET mo_unitaire = NULL, prix_piece_unitaire = NULL WHERE fiche_id = p_id;
    UPDATE ot_fiches SET statut = 'a_valider', total_ht = NULL, valide_par = NULL, valide_le = NULL,
                         modifie_le = clock_timestamp()
     WHERE id = p_id;
  ELSE
    UPDATE ot_fiches
       SET statut = p_statut, modifie_le = clock_timestamp(),
           envoye_le = CASE WHEN p_statut = 'envoyee' THEN now() ELSE envoye_le END
     WHERE id = p_id;
  END IF;
  RETURN _ot_fiche_json(p_id) || jsonb_build_object('ok', true)
         || CASE WHEN v_stock IS NOT NULL THEN jsonb_build_object('stock', v_stock) ELSE '{}'::jsonb END;
END;
$function$;

CREATE OR REPLACE FUNCTION public.ot_fiche_stock(p_id bigint, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_f       ot_fiches;
  v_prefixe text;
  v_note    text;
  v_sorties jsonb;
  v_entrees jsonb;
  v_r1      jsonb;
  v_r2      jsonb;
BEGIN
  SELECT * INTO v_f FROM ot_fiches WHERE id = p_id;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'message', 'Fiche introuvable'); END IF;
  IF v_f.statut = 'annulee' THEN RETURN jsonb_build_object('ok', false, 'message', 'Fiche annulée'); END IF;
  PERFORM pg_advisory_xact_lock(hashtext('ot_stock:' || v_f.code_planning));
  v_prefixe := '[Pose ' || v_f.code_planning || ']';
  v_note := v_prefixe || ' ' || coalesce(nullif(btrim(concat_ws(' ', v_f.type_module, v_f.numero_module)), ''), v_f.code_planning)
            || ' · fiche OT ' || coalesce(v_f.numero_ot, 'n° ' || v_f.id);

  WITH cible AS (SELECT * FROM _ot_stock_cible(p_id)),
  deja AS (
    SELECT m.ref, sum(CASE m.type WHEN 'sortie' THEN m.quantite WHEN 'entrée' THEN -m.quantite ELSE 0 END) AS q
      FROM stock_mouvements m
     WHERE left(m.note, length(v_prefixe)) = v_prefixe
     GROUP BY m.ref
  ), ecart AS (
    SELECT coalesce(c.ref, d.ref) AS ref, round(coalesce(c.quantite, 0) - coalesce(d.q, 0), 3) AS e
      FROM cible c FULL JOIN deja d ON d.ref = c.ref
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('ref', ref, 'qty', e) ORDER BY ref) FILTER (WHERE e > 0), '[]'::jsonb),
         coalesce(jsonb_agg(jsonb_build_object('ref', ref, 'qty', -e) ORDER BY ref) FILTER (WHERE e < 0), '[]'::jsonb)
    INTO v_sorties, v_entrees
    FROM ecart;

  IF jsonb_array_length(v_sorties) > 0 THEN
    v_r1 := stock_ajouter('sortie', p_par, v_note, v_sorties);
    IF (v_r1->>'ok')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'Sortie de stock impossible : %', v_r1->>'message'; END IF;
  END IF;
  IF jsonb_array_length(v_entrees) > 0 THEN
    v_r2 := stock_ajouter('entrée', p_par, v_note || ' · correction (trop sorti)', v_entrees);
    IF (v_r2->>'ok')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'Retour en stock impossible : %', v_r2->>'message'; END IF;
  END IF;
  UPDATE ot_fiches SET stock_le = now() WHERE id = p_id;
  RETURN jsonb_build_object('ok', true, 'sorties', v_sorties, 'entrees', v_entrees);
END;
$function$;

CREATE OR REPLACE FUNCTION public.ot_fiche_stock_net(p_id bigint, p_rendre boolean, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_f       ot_fiches;
  v_prefixe text;
  v_pieces  jsonb;
  v_r       jsonb;
BEGIN
  SELECT * INTO v_f FROM ot_fiches WHERE id = p_id;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'message', 'Fiche introuvable'); END IF;
  PERFORM pg_advisory_xact_lock(hashtext('ot_stock:' || v_f.code_planning));
  v_prefixe := '[Pose ' || v_f.code_planning || ']';

  SELECT coalesce(jsonb_agg(jsonb_build_object('ref', s.ref, 'qty', s.q, 'description', coalesce(a.description, '')) ORDER BY s.ref), '[]'::jsonb)
    INTO v_pieces
    FROM (SELECT m.ref, round(sum(CASE m.type WHEN 'sortie' THEN m.quantite WHEN 'entrée' THEN -m.quantite ELSE 0 END), 3) AS q
            FROM stock_mouvements m
           WHERE left(m.note, length(v_prefixe)) = v_prefixe
           GROUP BY m.ref) s
    LEFT JOIN stock_articles a ON a.ref = s.ref
   WHERE s.q > 0;

  IF NOT coalesce(p_rendre, false) THEN
    RETURN jsonb_build_object('ok', true, 'pieces', v_pieces);
  END IF;
  IF v_f.statut <> 'annulee' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Remise en stock seulement pour une fiche annulée');
  END IF;
  IF jsonb_array_length(v_pieces) = 0 THEN
    RETURN jsonb_build_object('ok', true, 'pieces', v_pieces, 'rendu', false);
  END IF;
  v_r := stock_ajouter('entrée', p_par,
           v_prefixe || ' ' || coalesce(nullif(btrim(concat_ws(' ', v_f.type_module, v_f.numero_module)), ''), v_f.code_planning)
             || ' · annulation de la fiche OT ' || coalesce(v_f.numero_ot, 'n° ' || v_f.id),
           (SELECT jsonb_agg(jsonb_build_object('ref', p->>'ref', 'qty', (p->>'qty')::numeric)) FROM jsonb_array_elements(v_pieces) p));
  IF (v_r->>'ok')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'Retour en stock impossible : %', v_r->>'message'; END IF;
  RETURN jsonb_build_object('ok', true, 'pieces', v_pieces, 'rendu', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.ot_fiches_liste(p_statuts text[] DEFAULT NULL::text[])
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', f.id, 'code_planning', f.code_planning, 'numero_module', f.numero_module,
      'agence', f.agence, 'type_module', f.type_module, 'numero_ot', f.numero_ot, 'statut', f.statut,
      'commentaire', f.commentaire, 'modele', f.modele,
      'total_ht', coalesce(f.total_ht, (_ot_totaux(f.id)->>'total')::numeric),
      'saisi_par', f.saisi_par, 'cree_le', _stock_iso(f.cree_le), 'modifie_le', _stock_iso(f.modifie_le),
      'valide_le', _stock_iso(f.valide_le), 'envoye_le', _stock_iso(f.envoye_le),
      'stock_le', _stock_iso(f.stock_le),
      'documents', f.documents,
      'nb_lignes', (SELECT count(*) FROM ot_lignes l WHERE l.fiche_id = f.id AND coalesce(l.quantite, 0) > 0),
      'montant_devis', CASE WHEN f.modele <> 'etabli' AND f.chiffrage_id IS NOT NULL THEN
        (SELECT jsonb_build_object('numero', c.numero || CASE WHEN c.indice <> '' THEN '-' || c.indice ELSE '' END,
                                   'total_ht', c.total_ht, 'force', f.montant_force)
           FROM chiffrages c WHERE c.id = f.chiffrage_id AND c.statut = 'commande') END)
      ORDER BY f.modifie_le DESC, f.id DESC), '[]'::jsonb)
    FROM ot_fiches f
   WHERE CASE WHEN coalesce(array_length(p_statuts, 1), 0) = 0 THEN f.statut <> 'annulee'
              ELSE f.statut = ANY (p_statuts) END;
$function$;

CREATE OR REPLACE FUNCTION public.ot_fiches_travaux(p_codes text[], p_texte text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_n        integer;
  v_validees jsonb;
BEGIN
  WITH maj AS (
    UPDATE ot_fiches
       SET commentaire = btrim(coalesce(p_texte, '')), modifie_le = now()
     WHERE upper(btrim(code_planning)) IN (SELECT upper(btrim(c)) FROM unnest(p_codes) c)
       AND statut IN ('brouillon', 'a_valider', 'validee')
       AND coalesce(commentaire, '') IS DISTINCT FROM btrim(coalesce(p_texte, ''))
    RETURNING statut, numero_ot, code_planning, documents
  )
  SELECT count(*),
         coalesce(jsonb_agg(jsonb_build_object('code', code_planning, 'numero_ot', numero_ot))
                  FILTER (WHERE statut = 'validee' AND documents IS NOT NULL), '[]'::jsonb)
    INTO v_n, v_validees
    FROM maj;
  RETURN jsonb_build_object('ok', true, 'fiches', v_n, 'validees', v_validees);
END;
$function$;

CREATE OR REPLACE FUNCTION public.ot_historique_a_reporter()
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT jsonb_build_object(
    'colonnes', (SELECT colonnes FROM ot_historique_import WHERE id = 1),
    'lignes', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
               'id', f.id, 'numero', f.numero_ot, 'code', f.code_planning, 'module', f.numero_module,
               'agence', coalesce(nullif(f.documents->>'agence', ''), f.agence),
               'type', upper(left(btrim(coalesce(f.type_module, '')), 1)),
               'date', _ot_fiche_date(f), 'total', f.total_ht,
               'op', (SELECT coalesce(jsonb_object_agg(k, q), '{}'::jsonb) FROM (
                        SELECT btrim(l->>'op_code') AS k, sum((l->>'quantite')::numeric) AS q
                          FROM jsonb_array_elements(ot_fiche_documents(f.id)->'lignes') l
                         WHERE coalesce((l->>'quantite')::numeric, 0) > 0 AND coalesce(btrim(l->>'op_code'), '') <> ''
                         GROUP BY 1) t))
             ORDER BY f.numero_ot DESC)
        FROM _ot_fiches_hors_excel() f), '[]'::jsonb));
$function$;

CREATE OR REPLACE FUNCTION public.ot_historique_ajouter(p_numeros text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_nb integer;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('ot_numero'));
  INSERT INTO ot_historique (numero, code_planning, numero_module, agence, type_lettre, date_fin, annee, mois, total)
  SELECT f.numero_ot, f.code_planning, f.numero_module,
         coalesce(nullif(f.documents->>'agence', ''), f.agence),
         upper(left(btrim(coalesce(f.type_module, '')), 1)),
         _ot_fiche_date(f),
         extract(year FROM _ot_fiche_date(f))::integer, extract(month FROM _ot_fiche_date(f))::integer,
         f.total_ht
    FROM _ot_fiches_hors_excel() f
   WHERE f.numero_ot = ANY (coalesce(p_numeros, '{}'::text[]));
  GET DIAGNOSTICS v_nb = ROW_COUNT;
  RETURN jsonb_build_object('ok', true, 'nb', v_nb);
END;
$function$;

CREATE OR REPLACE FUNCTION public.ot_historique_codes()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce(jsonb_object_agg(c.code, c.numero), '{}'::jsonb)
    FROM (SELECT DISTINCT ON (upper(btrim(h.code_planning))) upper(btrim(h.code_planning)) AS code, h.numero
            FROM ot_historique h
           WHERE btrim(coalesce(h.code_planning, '')) <> ''
             AND h.annee >= extract(year FROM now())::integer - 1
           ORDER BY upper(btrim(h.code_planning)), h.numero DESC) c;
$function$;

CREATE OR REPLACE FUNCTION public.ot_historique_importer(p_lignes jsonb, p_colonnes jsonb, p_par text, p_fichier text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_nb integer;
BEGIN
  IF jsonb_typeof(p_lignes) <> 'array' OR jsonb_array_length(p_lignes) < 100 THEN
    RETURN jsonb_build_object('ok', false, 'message',
      'Historique trop court (' || coalesce(jsonb_array_length(p_lignes), 0) || ' lignes) : mauvais fichier ?');
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('ot_numero'));
  DELETE FROM ot_historique WHERE true;
  INSERT INTO ot_historique (numero, code_planning, numero_module, agence, type_lettre, date_fin, annee, mois, total)
  SELECT nullif(btrim(x->>'numero'), ''), nullif(upper(btrim(x->>'code')), ''), nullif(btrim(x->>'module'), ''),
         nullif(btrim(x->>'agence'), ''), nullif(btrim(x->>'type'), ''),
         CASE WHEN x->>'date' ~ '^\d{4}-\d{2}-\d{2}$' THEN (x->>'date')::date END,
         CASE WHEN x->>'annee' ~ '^\d{4}$' THEN (x->>'annee')::integer END,
         CASE WHEN x->>'mois' ~ '^\d{1,2}$' THEN (x->>'mois')::integer END,
         CASE WHEN x->>'total' ~ '^-?\d+(\.\d+)?$' THEN round((x->>'total')::numeric, 2) END
    FROM jsonb_array_elements(p_lignes) x;
  GET DIAGNOSTICS v_nb = ROW_COUNT;
  INSERT INTO ot_historique_import (id, colonnes, nb, fichier, importe_par, importe_le)
  VALUES (1, p_colonnes, v_nb, btrim(coalesce(p_fichier, '')), btrim(coalesce(p_par, '')), now())
  ON CONFLICT (id) DO UPDATE SET colonnes = EXCLUDED.colonnes, nb = EXCLUDED.nb, fichier = EXCLUDED.fichier,
                                 importe_par = EXCLUDED.importe_par, importe_le = EXCLUDED.importe_le;
  RETURN jsonb_build_object('ok', true, 'nb', v_nb,
    'prochain', to_char(now() AT TIME ZONE 'Europe/Paris', 'YYMMDD') || '-' || lpad(_ot_prochain_numero()::text, 4, '0'));
END;
$function$;

CREATE OR REPLACE FUNCTION public.ot_mode()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT jsonb_build_object('essai', _ot_parametre('essai'));
$function$;

CREATE OR REPLACE FUNCTION public.ot_sans_ot_definir(p_code text, p_motif text, p_detail text, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_code  text := upper(btrim(coalesce(p_code, '')));
  v_motif text := nullif(btrim(coalesce(p_motif, '')), '');
BEGIN
  IF v_code = '' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Code planning manquant');
  END IF;
  IF v_motif IS NULL THEN
    DELETE FROM ot_sans_ot WHERE code_planning = v_code;
    RETURN jsonb_build_object('ok', true, 'sans_ot', null);
  END IF;
  IF v_motif NOT IN ('vente', 'epave', 'ferraillage', 'sans_travaux', 'autre') THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Motif inconnu');
  END IF;
  IF EXISTS (SELECT 1 FROM ot_fiches WHERE code_planning = v_code AND statut IN ('brouillon', 'a_valider', 'validee', 'envoyee')) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Ce module a déjà une fiche d''opérations : annulez-la d''abord');
  END IF;
  INSERT INTO ot_sans_ot (code_planning, motif, detail, par)
  VALUES (v_code, v_motif, btrim(coalesce(p_detail, '')), btrim(coalesce(p_par, '')))
  ON CONFLICT (code_planning) DO UPDATE SET motif = EXCLUDED.motif, detail = EXCLUDED.detail, par = EXCLUDED.par, le = now();
  RETURN jsonb_build_object('ok', true, 'sans_ot', (SELECT jsonb_build_object('code_planning', s.code_planning, 'motif', s.motif,
           'detail', s.detail, 'par', s.par, 'le', _stock_iso(s.le)) FROM ot_sans_ot s WHERE s.code_planning = v_code));
END;
$function$;

CREATE OR REPLACE FUNCTION public.ot_sans_ot_liste()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce(jsonb_agg(jsonb_build_object('code_planning', s.code_planning, 'motif', s.motif, 'detail', s.detail,
                                               'par', s.par, 'le', _stock_iso(s.le)) ORDER BY s.le DESC), '[]'::jsonb)
    FROM ot_sans_ot s;
$function$;

CREATE OR REPLACE FUNCTION public.ot_tableau_bord()
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  WITH toutes AS (
    SELECT annee, mois, total, 'excel' AS source FROM ot_historique
     WHERE annee BETWEEN 2000 AND 2100 AND mois BETWEEN 1 AND 12
    UNION ALL
    SELECT extract(year FROM _ot_fiche_date(f))::integer, extract(month FROM _ot_fiche_date(f))::integer,
           f.total_ht, 'pwa'
      FROM _ot_fiches_hors_excel() f
  ), parmois AS (
    SELECT annee, mois, count(*) AS nb, coalesce(sum(total), 0) AS total,
           count(*) FILTER (WHERE source = 'pwa') AS nb_pwa
      FROM toutes GROUP BY annee, mois
  )
  SELECT jsonb_build_object(
    'mois', coalesce((SELECT jsonb_agg(jsonb_build_object('annee', annee, 'mois', mois, 'nb', nb,
                                                          'total', total, 'nb_pwa', nb_pwa)
                                       ORDER BY annee, mois) FROM parmois), '[]'::jsonb),
    'import', (SELECT jsonb_build_object('nb', nb, 'fichier', fichier, 'par', importe_par, 'le', importe_le)
                 FROM ot_historique_import WHERE id = 1),
    'a_reporter', (SELECT count(*) FROM _ot_fiches_hors_excel()),
    'essai', _ot_parametre('essai'),
    'prochain', to_char(now() AT TIME ZONE 'Europe/Paris', 'YYMMDD') || '-' || lpad(_ot_prochain_numero()::text, 4, '0'));
$function$;

CREATE OR REPLACE FUNCTION public.ot_tarif_modifier(p_type text, p_cle text, p_valeurs jsonb, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_cle   text := btrim(coalesce(p_cle, ''));
  v       jsonb := coalesce(p_valeurs, '{}'::jsonb);
  v_avant jsonb;
  v_apres jsonb;
  v_n     integer := 0;
  v_photo bigint;
BEGIN
  IF v_cle = '' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Clé manquante');
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_each(v) e
              WHERE e.key IN ('mo', 'mo_base', 'temps_min', 'prix_piece', 'mo_plafond', 'valeur')
                AND (jsonb_typeof(e.value) NOT IN ('number', 'null')
                     OR (jsonb_typeof(e.value) = 'number' AND (e.value #>> '{}')::numeric < 0))) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Montant invalide');
  END IF;
  IF v ? 'mode' AND jsonb_typeof(v->'mode') <> 'null'
     AND v->>'mode' NOT IN ('temps', 'base', 'heure', 'minute', 'impose') THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Mode inconnu');
  END IF;

  IF p_type = 'reference' THEN
    SELECT to_jsonb(r) INTO v_avant FROM ot_references r WHERE r.ref = v_cle;
    INSERT INTO ot_references (ref, description)
    VALUES (v_cle, coalesce(v->>'description', (SELECT description FROM stock_articles WHERE ref = v_cle), ''))
    ON CONFLICT (ref) DO NOTHING;
    UPDATE ot_references SET
      description = CASE WHEN v ? 'description' THEN btrim(coalesce(v->>'description', '')) ELSE description END,
      categorie   = CASE WHEN v ? 'categorie' THEN btrim(coalesce(v->>'categorie', '')) ELSE categorie END,
      unite       = CASE WHEN v ? 'unite' THEN coalesce(nullif(btrim(v->>'unite'), ''), 'unité') ELSE unite END,
      mode        = CASE WHEN v ? 'mode' THEN v->>'mode' ELSE mode END,
      temps_min   = CASE WHEN v ? 'temps_min' THEN (v->>'temps_min')::numeric ELSE temps_min END,
      mo_base     = CASE WHEN v ? 'mo_base' THEN (v->>'mo_base')::numeric
                         WHEN v ? 'mo' AND (CASE WHEN v ? 'mode' THEN v->>'mode' ELSE mode END) = 'base'
                           THEN (v->>'mo')::numeric * _ot_parametre('taux_base') / _ot_parametre('taux_horaire')
                         ELSE mo_base END,
      mo          = CASE WHEN v ? 'mo' THEN (v->>'mo')::numeric ELSE mo END,
      prix_piece  = CASE WHEN v ? 'prix_piece' THEN (v->>'prix_piece')::numeric ELSE prix_piece END,
      mo_plafond  = CASE WHEN v ? 'mo_plafond' THEN (v->>'mo_plafond')::numeric ELSE mo_plafond END,
      modifie_le  = now()
     WHERE ref = v_cle;
    IF EXISTS (SELECT 1 FROM ot_references WHERE ref = v_cle AND (
         (mode = 'temps' AND NOT coalesce(temps_min, 0) > 0) OR
         (mode = 'base'  AND mo_base IS NULL) OR
         (mode = 'impose' AND mo IS NULL))) THEN
      RAISE EXCEPTION USING MESSAGE = 'Mode incomplet : indiquez le prix';
    END IF;
    UPDATE ot_references SET
      mo_base = CASE WHEN mode = 'temps' THEN ceil(temps_min * _ot_parametre('taux_base') / 60) ELSE mo_base END,
      mo = CASE WHEN mode IN ('temps', 'base', 'heure', 'minute')
                THEN _ot_mo_calculee(mode, temps_min, mo_base, _ot_parametre('taux_horaire'), _ot_parametre('taux_base'))
                WHEN mode IS NULL THEN NULL ELSE mo END
     WHERE ref = v_cle;
    SELECT to_jsonb(r) INTO v_apres FROM ot_references r WHERE r.ref = v_cle;
  ELSIF p_type = 'forfait' THEN
    IF v ? 'type' AND coalesce(v->>'type', '') NOT IN ('module', 'container', 'etabli') THEN
      RETURN jsonb_build_object('ok', false, 'message', 'Type de forfait inconnu');
    END IF;
    IF coalesce((v->>'creer')::boolean, false) THEN
      -- Création (2026-11-30) : code libre, en majuscules, qui ne doit se confondre avec rien d'autre sur une fiche.
      v_cle := upper(v_cle);
      IF v_cle !~ '^[A-Z0-9][A-Z0-9-]{0,11}$' THEN
        RETURN jsonb_build_object('ok', false, 'message', 'Code invalide : lettres, chiffres et tirets, 12 caractères au plus');
      END IF;
      IF EXISTS (SELECT 1 FROM ot_forfaits WHERE upper(lettre) = v_cle) THEN
        RETURN jsonb_build_object('ok', false, 'message', 'Ce code de forfait existe déjà : ' || v_cle);
      END IF;
      IF EXISTS (SELECT 1 FROM ot_references WHERE upper(ref) = v_cle) OR EXISTS (SELECT 1 FROM stock_articles WHERE upper(ref) = v_cle) THEN
        RETURN jsonb_build_object('ok', false, 'message', 'Ce code est déjà une référence de pièce : ' || v_cle);
      END IF;
      IF btrim(coalesce(v->>'intitule', '')) = '' THEN
        RETURN jsonb_build_object('ok', false, 'message', 'Intitulé manquant');
      END IF;
      IF NOT v ? 'type' THEN
        RETURN jsonb_build_object('ok', false, 'message', 'Type manquant (module, container ou établi)');
      END IF;
      IF jsonb_typeof(v->'mo') IS DISTINCT FROM 'number' THEN
        RETURN jsonb_build_object('ok', false, 'message', 'Main-d''œuvre manquante');
      END IF;
      INSERT INTO ot_forfaits (lettre, intitule, type, mo_base, mo, prix_piece, ordre, modifie_le)
      VALUES (v_cle, btrim(v->>'intitule'), v->>'type', 0, 0, 0,
              (SELECT coalesce(max(ordre), 0) + 10 FROM ot_forfaits WHERE type = v->>'type'), now());
      v_avant := NULL;
    ELSE
      SELECT to_jsonb(f) INTO v_avant FROM ot_forfaits f WHERE f.lettre = v_cle;
      IF v_avant IS NULL THEN
        RETURN jsonb_build_object('ok', false, 'message', 'Forfait inconnu : ' || v_cle);
      END IF;
    END IF;
    UPDATE ot_forfaits SET
      intitule   = CASE WHEN v ? 'intitule' AND btrim(coalesce(v->>'intitule', '')) <> '' THEN btrim(v->>'intitule') ELSE intitule END,
      type       = CASE WHEN v ? 'type' THEN v->>'type' ELSE type END,
      mo_base    = CASE WHEN v ? 'mo' THEN coalesce((v->>'mo')::numeric, 0) * _ot_parametre('taux_base') / _ot_parametre('taux_horaire')
                        WHEN v ? 'mo_base' THEN coalesce((v->>'mo_base')::numeric, 0) ELSE mo_base END,
      prix_piece = CASE WHEN v ? 'prix_piece' THEN coalesce((v->>'prix_piece')::numeric, 0) ELSE prix_piece END,
      modifie_le = now()
     WHERE lettre = v_cle;
    UPDATE ot_forfaits SET mo = _ot_arrondi_sup(mo_base * _ot_parametre('taux_horaire') / _ot_parametre('taux_base'))
     WHERE lettre = v_cle;
    SELECT to_jsonb(f) INTO v_apres FROM ot_forfaits f WHERE f.lettre = v_cle;
  ELSIF p_type = 'parametre' THEN
    SELECT to_jsonb(p) INTO v_avant FROM ot_parametres p WHERE p.cle = v_cle;
    IF v_avant IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'message', 'Paramètre inconnu : ' || v_cle);
    END IF;
    IF jsonb_typeof(v->'valeur') <> 'number' OR (v->>'valeur')::numeric <= 0 THEN
      RETURN jsonb_build_object('ok', false, 'message', 'Valeur invalide');
    END IF;
    IF v_cle IN ('taux_horaire', 'taux_base') THEN
      v_photo := _ot_photo_tarifs(p_par, 'Avant le passage du ' || CASE v_cle WHEN 'taux_horaire' THEN 'taux horaire' ELSE 'taux de base' END
                 || ' de ' || (v_avant->>'valeur') || ' à ' || (v->>'valeur') || ' €/h');
    END IF;
    UPDATE ot_parametres SET valeur = (v->>'valeur')::numeric WHERE cle = v_cle;
    IF v_cle IN ('taux_horaire', 'taux_base') THEN
      v_n := _ot_recalculer_tarifs();
    END IF;
    SELECT to_jsonb(p) INTO v_apres FROM ot_parametres p WHERE p.cle = v_cle;
    v_apres := v_apres || jsonb_build_object('tarifs_recalcules', v_n, 'photo', v_photo);
  ELSE
    RETURN jsonb_build_object('ok', false, 'message', 'Type inconnu : ' || coalesce(p_type, '?'));
  END IF;

  INSERT INTO ot_tarifs_journal (par, type, cle, avant, apres)
  VALUES (btrim(coalesce(p_par, '')), p_type, v_cle, v_avant, v_apres);
  RETURN jsonb_build_object('ok', true, 'avant', v_avant, 'apres', v_apres, 'recalcules', v_n);
EXCEPTION WHEN raise_exception THEN
  RETURN jsonb_build_object('ok', false, 'message', SQLERRM);
END;
$function$;

CREATE OR REPLACE FUNCTION public.ot_tarifs()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT jsonb_build_object(
    'parametres', (SELECT jsonb_object_agg(cle, valeur) FROM ot_parametres),
    'forfaits', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'lettre', f.lettre, 'intitule', f.intitule, 'type', f.type, 'ordre', f.ordre,
        'mo', f.mo, 'mo_base', f.mo_base, 'prix_piece', f.prix_piece,
        'pieces', coalesce((SELECT jsonb_agg(jsonb_build_object('ref', p.ref, 'qte', p.qte) ORDER BY p.ref)
                              FROM ot_forfait_pieces p WHERE p.lettre = f.lettre), '[]'::jsonb))
        ORDER BY f.lettre) FROM ot_forfaits f), '[]'::jsonb),
    'references', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'ref', r.ref, 'description', r.description, 'categorie', r.categorie, 'unite', r.unite,
        'op_code', r.op_code, 'mode', r.mode, 'temps_min', r.temps_min, 'mo_base', r.mo_base, 'mo', r.mo,
        'prix_piece', r.prix_piece, 'mo_plafond', r.mo_plafond) ORDER BY r.ref) FROM ot_references r), '[]'::jsonb));
$function$;

CREATE OR REPLACE FUNCTION public.ot_tarifs_journal_liste(p_limit integer DEFAULT 200)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce(jsonb_agg(jsonb_build_object('le', _stock_iso(j.le), 'par', j.par, 'type', j.type,
                                               'cle', j.cle, 'avant', j.avant, 'apres', j.apres)
                            ORDER BY j.le DESC, j.id DESC), '[]'::jsonb)
    FROM (SELECT * FROM ot_tarifs_journal ORDER BY le DESC, id DESC LIMIT greatest(coalesce(p_limit, 200), 1)) j;
$function$;

CREATE OR REPLACE FUNCTION public.ot_tarifs_photo(p_id bigint)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce((SELECT jsonb_build_object('id', id, 'le', _stock_iso(le), 'par', par, 'motif', motif,
           'taux_horaire', taux_horaire, 'taux_base', taux_base, 'references', refs, 'forfaits', forfaits)
           FROM ot_tarifs_photos WHERE id = p_id),
         jsonb_build_object('ok', false, 'message', 'Photo introuvable'));
$function$;

CREATE OR REPLACE FUNCTION public.ot_tarifs_photos_liste()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', id, 'le', _stock_iso(le), 'par', par, 'motif', motif,
           'taux_horaire', taux_horaire, 'nb_refs', jsonb_array_length(refs), 'nb_forfaits', jsonb_array_length(forfaits))
           ORDER BY le DESC, id DESC), '[]'::jsonb)
    FROM ot_tarifs_photos;
$function$;

CREATE OR REPLACE FUNCTION public.ot_taux_apercu(p_taux numeric)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  WITH p AS (SELECT _ot_parametre('taux_horaire') AS t, _ot_parametre('taux_base') AS tb),
  ch AS (
    SELECT 'reference' AS type, r.ref AS cle, r.description, r.mo AS avant,
           _ot_mo_calculee(r.mode, r.temps_min, r.mo_base, p_taux, p.tb) AS apres
      FROM ot_references r, p WHERE r.mode IN ('temps', 'base', 'heure', 'minute')
    UNION ALL
    SELECT 'forfait', f.lettre, f.intitule, f.mo, _ot_arrondi_sup(f.mo_base * p_taux / p.tb)
      FROM ot_forfaits f, p WHERE f.mo_base IS NOT NULL
  )
  SELECT jsonb_build_object(
    'taux_actuel', (SELECT t FROM p), 'taux_nouveau', p_taux,
    'nb', (SELECT count(*) FROM ch WHERE avant IS DISTINCT FROM apres),
    'changements', coalesce((SELECT jsonb_agg(jsonb_build_object('type', type, 'cle', cle, 'description', description,
                     'avant', avant, 'apres', apres) ORDER BY type DESC, cle) FROM ch WHERE avant IS DISTINCT FROM apres), '[]'::jsonb),
    'imposes', coalesce((SELECT jsonb_agg(jsonb_build_object('ref', ref, 'description', description, 'mo', mo, 'temps_min', temps_min)
                     ORDER BY ref) FROM ot_references WHERE mode = 'impose'), '[]'::jsonb));
$function$;

CREATE OR REPLACE FUNCTION public.planning_miroir_appliquer(p_feuille text, p_lignes jsonb, p_ordre jsonb DEFAULT NULL::jsonb, p_etat jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_ecrites  integer := 0;
  v_retirees integer := 0;
BEGIN
  IF p_feuille NOT IN ('planning', 'archive', 'arrivees') THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Feuille inconnue : ' || coalesce(p_feuille, ''));
  END IF;

  IF jsonb_typeof(p_lignes) = 'array' AND jsonb_array_length(p_lignes) > 0 THEN
    IF p_feuille = 'arrivees' THEN
      INSERT INTO arrivees AS a (cle, rang, ligne, code, type, num_module, plaques, num_serie, chauffeur, lv, date_arrivee, agence,
                                 bt, pastille, destination, commentaire, longueur_ml, parti, saisi_par, lien_reception, brut, empreinte)
      SELECT r.cle, r.rang, r.ligne, r.code, r.type, r.num_module, r.plaques, r.num_serie, r.chauffeur, r.lv, r.date_arrivee, r.agence,
             r.bt, r.pastille, r.destination, r.commentaire, r.longueur_ml, coalesce(r.parti, false), r.saisi_par, r.lien_reception,
             r.brut, r.empreinte
        FROM jsonb_populate_recordset(NULL::arrivees, p_lignes) r
      ON CONFLICT (cle) DO UPDATE SET
        rang = EXCLUDED.rang, ligne = EXCLUDED.ligne, code = EXCLUDED.code, type = EXCLUDED.type, num_module = EXCLUDED.num_module,
        plaques = EXCLUDED.plaques, num_serie = EXCLUDED.num_serie, chauffeur = EXCLUDED.chauffeur, lv = EXCLUDED.lv,
        date_arrivee = EXCLUDED.date_arrivee, agence = EXCLUDED.agence, bt = EXCLUDED.bt, pastille = EXCLUDED.pastille,
        destination = EXCLUDED.destination, commentaire = EXCLUDED.commentaire, longueur_ml = EXCLUDED.longueur_ml,
        parti = EXCLUDED.parti, saisi_par = EXCLUDED.saisi_par, lien_reception = EXCLUDED.lien_reception, brut = EXCLUDED.brut,
        empreinte = EXCLUDED.empreinte, maj_le = now()
      WHERE a.empreinte IS DISTINCT FROM EXCLUDED.empreinte;
    ELSE
      INSERT INTO planning_lignes AS p (feuille, cle, rang, ligne, slct, code, chantier, agence, code_module, modele, description,
                                        date_cible, debut, fin, livraison_prevue, livraison_note, grutage, en_cours, a_controler,
                                        termine, mail, cmd, parti, de_cote, code_demande, commande, lv, lien_dossier, brut, empreinte)
      SELECT p_feuille, r.cle, r.rang, r.ligne, coalesce(r.slct, false), r.code, r.chantier, r.agence, r.code_module, r.modele,
             r.description, r.date_cible, r.debut, r.fin, r.livraison_prevue, r.livraison_note, coalesce(r.grutage, false),
             coalesce(r.en_cours, false), coalesce(r.a_controler, false), coalesce(r.termine, false), coalesce(r.mail, false),
             coalesce(r.cmd, false), coalesce(r.parti, false), coalesce(r.de_cote, false), r.code_demande, r.commande, r.lv,
             r.lien_dossier, r.brut, r.empreinte
        FROM jsonb_populate_recordset(NULL::planning_lignes, p_lignes) r
      ON CONFLICT (feuille, cle) DO UPDATE SET
        rang = EXCLUDED.rang, ligne = EXCLUDED.ligne, slct = EXCLUDED.slct, code = EXCLUDED.code, chantier = EXCLUDED.chantier,
        agence = EXCLUDED.agence, code_module = EXCLUDED.code_module, modele = EXCLUDED.modele, description = EXCLUDED.description,
        date_cible = EXCLUDED.date_cible, debut = EXCLUDED.debut, fin = EXCLUDED.fin, livraison_prevue = EXCLUDED.livraison_prevue,
        livraison_note = EXCLUDED.livraison_note, grutage = EXCLUDED.grutage, en_cours = EXCLUDED.en_cours,
        a_controler = EXCLUDED.a_controler, termine = EXCLUDED.termine, mail = EXCLUDED.mail, cmd = EXCLUDED.cmd,
        parti = EXCLUDED.parti, de_cote = EXCLUDED.de_cote, code_demande = EXCLUDED.code_demande, commande = EXCLUDED.commande,
        lv = EXCLUDED.lv, lien_dossier = EXCLUDED.lien_dossier, brut = EXCLUDED.brut, empreinte = EXCLUDED.empreinte, maj_le = now()
      WHERE p.empreinte IS DISTINCT FROM EXCLUDED.empreinte;
    END IF;
    GET DIAGNOSTICS v_ecrites = ROW_COUNT;
  END IF;

  IF jsonb_typeof(p_ordre) = 'array' THEN
    IF p_feuille = 'arrivees' THEN
      DELETE FROM arrivees a WHERE NOT EXISTS (SELECT 1 FROM jsonb_array_elements_text(p_ordre) o(cle) WHERE o.cle = a.cle);
      GET DIAGNOSTICS v_retirees = ROW_COUNT;
      UPDATE arrivees a SET rang = o.n FROM jsonb_array_elements_text(p_ordre) WITH ORDINALITY o(cle, n)
       WHERE a.cle = o.cle AND a.rang IS DISTINCT FROM o.n::integer;
    ELSE
      DELETE FROM planning_lignes p WHERE p.feuille = p_feuille
         AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements_text(p_ordre) o(cle) WHERE o.cle = p.cle);
      GET DIAGNOSTICS v_retirees = ROW_COUNT;
      UPDATE planning_lignes p SET rang = o.n FROM jsonb_array_elements_text(p_ordre) WITH ORDINALITY o(cle, n)
       WHERE p.feuille = p_feuille AND p.cle = o.cle AND p.rang IS DISTINCT FROM o.n::integer;
    END IF;
  END IF;

  IF v_ecrites + v_retirees > 0 THEN
    UPDATE planning_signal SET maj_le = now() WHERE id = 1;
  END IF;

  IF p_etat IS NOT NULL THEN
    INSERT INTO planning_miroir_etat AS e (feuille, synchro_le, lignes, ecrites, retirees, sans_code, doublons, duree_ms, erreur)
    VALUES (p_feuille, now(), (p_etat->>'lignes')::integer, (p_etat->>'ecrites')::integer + v_ecrites,
            v_retirees, (p_etat->>'sans_code')::integer, (p_etat->>'doublons')::integer, (p_etat->>'duree_ms')::integer,
            nullif(p_etat->>'erreur', ''))
    ON CONFLICT (feuille) DO UPDATE SET synchro_le = now(), lignes = EXCLUDED.lignes, ecrites = EXCLUDED.ecrites,
      retirees = EXCLUDED.retirees, sans_code = EXCLUDED.sans_code, doublons = EXCLUDED.doublons, duree_ms = EXCLUDED.duree_ms,
      erreur = EXCLUDED.erreur;
  END IF;

  RETURN jsonb_build_object('ok', true, 'ecrites', v_ecrites, 'retirees', v_retirees);
END;
$function$;

CREATE OR REPLACE FUNCTION public.planning_miroir_empreintes(p_feuille text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce(jsonb_object_agg(cle, empreinte), '{}'::jsonb) FROM (
    SELECT cle, empreinte FROM planning_lignes WHERE feuille = p_feuille AND p_feuille IN ('planning', 'archive')
    UNION ALL
    SELECT cle, empreinte FROM arrivees WHERE p_feuille = 'arrivees') x;
$function$;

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

CREATE OR REPLACE FUNCTION public.pointer_par_pin_employe(p_employe_id uuid, p_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE
  v_employe employes%ROWTYPE;
  v_bloc    record;
  v_heure   text;
  v_res     jsonb;
BEGIN
  PERFORM _exiger_kiosque_ou_admin_rh();

  PERFORM pg_advisory_xact_lock(hashtext('pin_essais:' || auth.uid()::text));

  SELECT * INTO v_bloc FROM _pin_blocage(auth.uid());
  IF v_bloc.bloque_jusqua IS NOT NULL THEN
    IF v_bloc.raison = 'jour' THEN
      RETURN jsonb_build_object('ok', false, 'bloque', true,
        'message', 'Code PIN bloqué jusqu''à demain (trop d''erreurs). Utilisez votre badge ou prévenez un responsable.');
    END IF;
    v_heure := to_char(v_bloc.bloque_jusqua AT TIME ZONE 'Europe/Paris', 'HH24"h"MI');
    RETURN jsonb_build_object('ok', false, 'bloque', true,
      'message', 'Trop d''erreurs : code PIN bloqué jusqu''à ' || v_heure || '. Utilisez votre badge en attendant.');
  END IF;

  IF coalesce(p_pin, '') !~ '^[0-9]{4}$' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Format PIN invalide (4 chiffres attendus).');
  END IF;

  SELECT * INTO v_employe
  FROM employes
  WHERE id = p_employe_id
    AND actif = true
    AND supprime = false
    AND (date_sortie IS NULL OR date_sortie >= current_date);
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Salarié introuvable.');
  END IF;
  IF v_employe.pin_hash IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Aucun code PIN défini : utilisez votre badge ou prévenez un responsable.');
  END IF;

  IF crypt(p_pin, v_employe.pin_hash) <> v_employe.pin_hash THEN
    INSERT INTO pin_essais (auth_user_id, resultat) VALUES (auth.uid(), 'echec');
    SELECT * INTO v_bloc FROM _pin_blocage(auth.uid());
    IF v_bloc.bloque_jusqua IS NOT NULL THEN
      INSERT INTO rh_journal (auteur, action, motif)
      VALUES ('Kiosque', 'PIN kiosque bloqué',
              CASE v_bloc.raison WHEN 'jour' THEN '10 erreurs dans la journée — bloqué jusqu''à demain'
                                 ELSE '3 erreurs en 10 min — bloqué 10 min' END);
      RETURN jsonb_build_object('ok', false, 'bloque', true,
        'message', 'Code PIN incorrect. Trop d''erreurs : code PIN bloqué '
          || CASE v_bloc.raison WHEN 'jour' THEN 'jusqu''à demain.' ELSE 'pendant 10 minutes.' END
          || ' Utilisez votre badge.');
    END IF;
    RETURN jsonb_build_object('ok', false, 'message', 'Code PIN incorrect.');
  END IF;

  v_res := _pointer_auto(v_employe.id, 'kiosque');
  IF NOT (v_res ->> 'ok')::boolean THEN
    RETURN v_res;
  END IF;
  INSERT INTO pin_essais (auth_user_id, resultat) VALUES (auth.uid(), 'ok');
  DELETE FROM pin_essais WHERE at < now() - interval '90 days';

  RETURN v_res || jsonb_build_object('id', v_employe.id, 'nom', v_employe.nom, 'prenom', v_employe.prenom);
END;
$function$;

CREATE OR REPLACE FUNCTION public.purger_employe_rh(p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE
  v_supprime boolean;
BEGIN
  PERFORM public._exiger_admin_rh();
  SELECT supprime INTO v_supprime FROM employes WHERE id = p_id;
  IF v_supprime IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Salarié introuvable.');
  END IF;
  IF NOT v_supprime THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Ce salarié doit d''abord être supprimé (corbeille) avant purge définitive.');
  END IF;

  DELETE FROM heures_corrections  WHERE employe_id = p_id;
  DELETE FROM jours_statut        WHERE employe_id = p_id;
  DELETE FROM semaines_validees   WHERE employe_id = p_id;
  DELETE FROM heures_journalieres WHERE employe_id = p_id;
  DELETE FROM pointages           WHERE employe_id = p_id;
  DELETE FROM conges              WHERE employe_id = p_id;
  DELETE FROM contrats            WHERE employe_id = p_id;
  DELETE FROM employes            WHERE id = p_id;

  RETURN jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.pwa_compte_creer(p_prenom text, p_nom text, p_role text, p_activites text[], p_pin text, p_employe uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE
  e    employes;
  v_id uuid;
BEGIN
  IF coalesce(p_role, '') NOT IN ('admin', 'utilisateur') THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Rôle invalide.');
  END IF;
  IF coalesce(array_length(p_activites, 1), 0) = 0 THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Au moins une activité requise.');
  END IF;
  IF coalesce(p_pin, '') !~ '^[0-9]{4}$' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'PIN invalide (4 chiffres attendus).');
  END IF;

  -- Toute personne est créée dans rh-metal (salarié ou personne externe) ; ici on n'active qu'un compte.
  SELECT * INTO e FROM employes WHERE id = p_employe;
  IF e.id IS NULL OR NOT _acces_applis(e) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Personne inconnue ou sans accès : créez-la d''abord dans rh-metal (salarié ou personne externe).');
  END IF;
  IF EXISTS (SELECT 1 FROM comptes_pwa WHERE employe_id = e.id) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Cet utilisateur a déjà un compte.');
  END IF;
  IF _pin_deja_pris(p_pin, e.id) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Ce PIN est déjà utilisé par un collègue : choisissez-en un autre.');
  END IF;

  UPDATE employes SET pin_hash = crypt(p_pin, gen_salt('bf', 12)), updated_at = now() WHERE id = e.id;
  INSERT INTO comptes_pwa (employe_id, role, activites)
  VALUES (e.id, p_role, p_activites)
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('ok', true, 'id', v_id, 'employeId', e.id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.pwa_compte_debloquer(p_compte uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  INSERT INTO connexion_pwa_essais (compte_id, resultat) VALUES (p_compte, 'deblocage');
  RETURN jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.pwa_compte_modifier(p_compte uuid, p_role text DEFAULT NULL::text, p_activites text[] DEFAULT NULL::text[], p_actif boolean DEFAULT NULL::boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF p_role IS NOT NULL AND p_role NOT IN ('admin', 'utilisateur') THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Rôle invalide.');
  END IF;
  IF p_activites IS NOT NULL AND coalesce(array_length(p_activites, 1), 0) = 0 THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Au moins une activité requise.');
  END IF;
  UPDATE comptes_pwa SET
    role      = coalesce(p_role, role),
    activites = coalesce(p_activites, activites),
    actif     = coalesce(p_actif, actif),
    updated_at = now()
  WHERE id = p_compte;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Compte introuvable.');
  END IF;
  RETURN jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.pwa_compte_supprimer(p_compte uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_employe uuid;
BEGIN
  DELETE FROM comptes_pwa WHERE id = p_compte RETURNING employe_id INTO v_employe;
  IF v_employe IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Compte introuvable.');
  END IF;
  UPDATE employes SET supprime = true, updated_at = now()
   WHERE id = v_employe AND classe_num IS NULL AND NOT is_rh_admin AND auth_user_id IS NULL;
  RETURN jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.pwa_comptes_connexion()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  WITH c AS (
    SELECT c.id, e.prenom, e.nom,
           e.prenom || ' ' || upper(left(e.nom, 1)) || '.' AS court
      FROM comptes_pwa c JOIN employes e ON e.id = c.employe_id
     WHERE c.actif AND _acces_applis(e)
  ), n AS (
    SELECT *, count(*) OVER (PARTITION BY court) AS homonymes FROM c
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', id,
           'nom', CASE WHEN homonymes > 1 THEN prenom || ' ' || nom ELSE court END)
           ORDER BY prenom, nom), '[]'::jsonb)
    FROM n;
$function$;

CREATE OR REPLACE FUNCTION public.pwa_comptes_liste()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_res jsonb := '[]'::jsonb;
  r record;
  b record;
BEGIN
  FOR r IN
    SELECT c.*, e.prenom, e.nom, e.pin_hash IS NOT NULL AS a_pin, e.classe_num IS NOT NULL AS a_fiche_rh,
           _acces_applis(e) AS present, e.acces_externe
      FROM comptes_pwa c JOIN employes e ON e.id = c.employe_id
     ORDER BY e.prenom, e.nom
  LOOP
    SELECT * INTO b FROM _connexion_pwa_blocage(r.id);
    v_res := v_res || jsonb_build_object(
      'id', r.id, 'prenom', r.prenom, 'nom', r.nom, 'role', r.role, 'actif', r.actif,
      'activites', to_jsonb(r.activites), 'employeId', r.employe_id, 'aFicheRh', r.a_fiche_rh,
      'present', r.present, 'externe', r.acces_externe, 'hasPIN', r.a_pin,
      'bloqueJusqua', b.bloque_jusqua, 'echecsJour', b.echecs_jour);
  END LOOP;
  RETURN v_res;
END;
$function$;

CREATE OR REPLACE FUNCTION public.pwa_connexion(p_compte uuid, p_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE
  c        comptes_pwa%ROWTYPE;
  e        employes%ROWTYPE;
  v_bloc   record;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('connexion_pwa:' || coalesce(p_compte::text, '')));

  SELECT * INTO c FROM comptes_pwa WHERE id = p_compte;
  IF NOT FOUND OR NOT c.actif THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Compte inconnu ou désactivé.');
  END IF;
  SELECT * INTO e FROM employes WHERE id = c.employe_id;
  IF NOT _acces_applis(e) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Accès fermé. Voir avec l''administrateur.');
  END IF;

  SELECT * INTO v_bloc FROM _connexion_pwa_blocage(c.id);
  IF v_bloc.bloque_jusqua IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'bloque', true, 'message',
      CASE v_bloc.raison WHEN 'jour'
        THEN 'Trop d''erreurs : connexion bloquée jusqu''à demain. Un administrateur peut débloquer.'
        ELSE 'Trop d''erreurs : réessayez à ' || to_char(v_bloc.bloque_jusqua AT TIME ZONE 'Europe/Paris', 'HH24"h"MI') || '.' END);
  END IF;

  IF coalesce(p_pin, '') !~ '^[0-9]{4}$' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Format PIN invalide (4 chiffres attendus).');
  END IF;

  IF e.pin_hash IS NULL OR crypt(p_pin, e.pin_hash) <> e.pin_hash THEN
    INSERT INTO connexion_pwa_essais (compte_id, resultat) VALUES (c.id, 'echec');
    SELECT * INTO v_bloc FROM _connexion_pwa_blocage(c.id);
    IF v_bloc.bloque_jusqua IS NOT NULL THEN
      INSERT INTO rh_journal (auteur, employe_id, action, motif)
      VALUES ('PWA', e.id, 'Connexion PWA bloquée',
              CASE v_bloc.raison WHEN 'jour' THEN '10 erreurs dans la journée — bloquée jusqu''à demain'
                                 ELSE '3 erreurs en 10 min — bloquée 10 min' END);
      RETURN jsonb_build_object('ok', false, 'bloque', true, 'message',
        'Code PIN incorrect. Trop d''erreurs : connexion bloquée '
        || CASE v_bloc.raison WHEN 'jour' THEN 'jusqu''à demain.' ELSE 'pendant 10 minutes.' END);
    END IF;
    RETURN jsonb_build_object('ok', false, 'message', 'Code PIN incorrect.');
  END IF;

  INSERT INTO connexion_pwa_essais (compte_id, resultat) VALUES (c.id, 'ok');
  DELETE FROM connexion_pwa_essais WHERE at < now() - interval '90 days';

  RETURN jsonb_build_object('ok', true, 'compte', c.id, 'prenom', e.prenom, 'nom', e.nom,
    'role', c.role, 'activites', to_jsonb(c.activites), 'pin_a_changer', false);
END;
$function$;

-- Statistiques du reconditionnement (2026-12-21, migration stats_recond ; 2026-12-22, migration stats_encours)
CREATE OR REPLACE FUNCTION public._stats_famille(p_modele text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
  SELECT CASE
    WHEN m = '' THEN 'Autres'
    WHEN m LIKE '%ETABLI%' THEN 'Établis'
    WHEN m ~ '^(LC ?[0-9]|CONTAINER)' THEN 'Containers'
    WHEN m ~ '(SANITAIRE|^WC|^602[01])' THEN 'Sanitaires'
    WHEN m ~ '(BATIX|MODULOX|ISOLOX|ECOLOX|SOLFAB|SOFRANEL|MONOBLOC)' THEN 'Modules'
    ELSE 'Autres' END
  FROM (SELECT upper(btrim(coalesce(p_modele, ''))) AS m) x;
$function$;

CREATE OR REPLACE FUNCTION public._stats_sans_facture(p_pas_ot boolean, p_chantier text, p_modele text, p_travaux text, p_ot boolean)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
  SELECT CASE
    WHEN p_pas_ot THEN 'Pas d''OT'
    WHEN ch ~ '(RITCHIE|\mRBSA\M|\mBCBJ\M|\mDRCB\M)' THEN 'Vente'
    WHEN mo LIKE '%ACHETE%' THEN 'Module acheté'
    WHEN ch ~ '^SNTD\M' THEN 'Site SONOTRAD'
    WHEN NOT p_ot AND tr LIKE '%RETOUR 24H%' THEN 'Expédition seule'
    WHEN tr LIKE '%VENTE%' THEN 'Vente'
    WHEN NOT p_ot AND ch ~ '^0?102\M' THEN 'Saint-Paterne sans OT'
    ELSE '' END
  FROM (SELECT upper(coalesce(p_chantier, '')) AS ch, upper(coalesce(p_modele, '')) AS mo, upper(coalesce(p_travaux, '')) AS tr) x;
$function$;

-- En-cours révisé le 2026-12-22 (migrations stats_encours puis stats_termines)
CREATE OR REPLACE FUNCTION public._stats_ot_passage(p_code text, p_debut timestamp with time zone, p_fin timestamp with time zone)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  SELECT EXISTS (SELECT 1 FROM ot_historique h WHERE h.code_planning = p_code
                    AND coalesce(h.date_fin, make_date(h.annee, h.mois, 1)) >= d)
      OR EXISTS (SELECT 1 FROM ot_fiches f WHERE f.code_planning = p_code AND f.statut IN ('validee', 'envoyee')
                    AND _ot_fiche_date(f) >= d)
  FROM (SELECT coalesce((coalesce(p_debut, p_fin) AT TIME ZONE 'Europe/Paris')::date - 60, '1900-01-01'::date) AS d) x;
$function$;

CREATE OR REPLACE FUNCTION public._stats_facture(p_annee integer)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  WITH par_code AS (
    SELECT DISTINCT ON (code) code, upper(btrim(coalesce(modele, ''))) AS modele, _stats_famille(modele) AS fam
      FROM planning_lignes ORDER BY code, (feuille = 'planning') DESC, rang
  ), fac AS (
    SELECT fm.code_planning AS code, fm.facture_numero AS num, fm.facture_date AS d, coalesce(fm.facture_ht, 0) AS ht, fm.source,
           coalesce(c.modele, '') AS modele, coalesce(c.fam, 'Autres') AS fam
      FROM facturation_modules fm LEFT JOIN par_code c ON c.code = fm.code_planning
     WHERE fm.statut = 'facture'
  ), acs AS (   -- dernier dossier ACS daté : les suivants attendent leur date (export ACS 2026)
    SELECT max(num) AS dernier FROM fac WHERE source = 'matrice' AND d IS NOT NULL AND num ~ '^[0-9]{6}$'
  ), adater AS (
    SELECT f.* FROM fac f, acs WHERE f.d IS NULL AND f.num ~ '^[0-9]{6}$' AND f.num > acs.dernier
  ), ots AS (
    SELECT upper(btrim(h.code_planning)) AS code, coalesce(h.total, 0) AS total
      FROM ot_historique h
     WHERE h.annee BETWEEN 2000 AND 2100 AND h.mois BETWEEN 1 AND 12
       AND extract(year FROM coalesce(h.date_fin, make_date(h.annee, h.mois, 1))) = p_annee
    UNION ALL
    SELECT upper(btrim(f.code_planning)), coalesce(f.total_ht, 0) FROM _ot_fiches_hors_excel() f
     WHERE extract(year FROM _ot_fiche_date(f)) = p_annee
  ), ot_c AS (SELECT coalesce(code, '') AS code, sum(total) AS ot FROM ots GROUP BY 1
  ), rap AS (   -- par matériel : OT de l'année d'un côté, facture de l'autre
    SELECT coalesce(o.code, f.code) AS code, coalesce(o.ot, 0) AS ot, f.num, f.d, f.ht,
           CASE WHEN extract(year FROM f.d) = p_annee THEN f.ht ELSE 0 END AS fac_n,
           f.code IS NOT NULL AS facture, a.code IS NOT NULL AS adater
      FROM ot_c o FULL JOIN fac f ON f.code = o.code LEFT JOIN adater a ON a.code = f.code
     WHERE o.code IS NOT NULL OR extract(year FROM f.d) = p_annee
  )
  SELECT jsonb_build_object(
    'mois', (SELECT coalesce(jsonb_agg(jsonb_build_object('annee', a, 'mois', m, 'nb', nb, 'ht', ht) ORDER BY a, m), '[]'::jsonb)
               FROM (SELECT extract(year FROM d)::integer AS a, extract(month FROM d)::integer AS m, count(*) AS nb, sum(ht) AS ht
                       FROM fac WHERE extract(year FROM d) IN (p_annee, p_annee - 1) GROUP BY 1, 2) x),
    'familles', (SELECT coalesce(jsonb_agg(jsonb_build_object('famille', fam, 'nb_n', nb_n, 'ht_n', ht_n, 'nb_p', nb_p, 'ht_p', ht_p)
                    ORDER BY array_position(ARRAY['Modules', 'Containers', 'Sanitaires', 'Établis', 'Autres'], fam)), '[]'::jsonb)
               FROM (SELECT fam, count(*) FILTER (WHERE extract(year FROM d) = p_annee) AS nb_n,
                            coalesce(sum(ht) FILTER (WHERE extract(year FROM d) = p_annee), 0) AS ht_n,
                            count(*) FILTER (WHERE extract(year FROM d) = p_annee - 1) AS nb_p,
                            coalesce(sum(ht) FILTER (WHERE extract(year FROM d) = p_annee - 1), 0) AS ht_p
                       FROM fac WHERE extract(year FROM d) IN (p_annee, p_annee - 1) GROUP BY fam) y),
    'a_dater', (SELECT jsonb_build_object('nb', count(*), 'ht', coalesce(sum(ht), 0)) FROM adater),
    'rappro', (SELECT coalesce(jsonb_agg(jsonb_build_object('code', r.code, 'modele', coalesce(c.modele, ''), 'ot', r.ot, 'fac_n', r.fac_n,
                    'facture', r.facture, 'num', r.num, 'date', r.d, 'ht', r.ht, 'adater', r.adater) ORDER BY r.code), '[]'::jsonb)
                 FROM rap r LEFT JOIN par_code c ON c.code = r.code WHERE r.ot <> r.fac_n));
$function$;

CREATE OR REPLACE FUNCTION public.stats_recond(p_annee integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_auj   date := (now() AT TIME ZONE 'Europe/Paris')::date;
  v_n_deb date;
  v_n_fin date;
  v_p_deb date;
  v_p_fin date;
  v_res   jsonb;
BEGIN
  IF p_annee IS NULL OR p_annee < 2000 OR p_annee > 2100 THEN p_annee := extract(year FROM v_auj)::integer; END IF;
  v_n_deb := make_date(p_annee, 1, 1);
  v_n_fin := least(make_date(p_annee, 12, 31), v_auj);
  v_p_deb := make_date(p_annee - 1, 1, 1);
  v_p_fin := (v_n_fin - interval '1 year')::date;

  -- lignes : tout le Planning (modèle d'un code) ; vd = part en vente / destruction (22/12, demande de Hugo : retiré
  -- des « terminés », qui faussaient la production)
  WITH lignes AS (
    SELECT p.feuille, p.rang, p.code, upper(btrim(coalesce(p.modele, ''))) AS modele, _stats_famille(p.modele) AS fam,
           (p.fin AT TIME ZONE 'Europe/Paris')::date AS fin,
           _stats_vente_destruction(so.motif, so.detail, p.chantier, p.description, _stats_ot_passage(p.code, p.debut, p.fin)) AS vd
      FROM planning_lignes p
      LEFT JOIN ot_sans_ot so ON so.code_planning = p.code
  ), prod AS (SELECT * FROM lignes WHERE NOT vd   -- matériels terminés comptés en production
  ), par_code AS (
    SELECT DISTINCT ON (code) code, modele, fam FROM lignes ORDER BY code, (feuille = 'planning') DESC, rang
  ), ots AS (
    SELECT h.code_planning AS code, coalesce(h.date_fin, make_date(h.annee, h.mois, 1)) AS d, coalesce(h.total, 0) AS total
      FROM ot_historique h WHERE h.annee BETWEEN 2000 AND 2100 AND h.mois BETWEEN 1 AND 12
    UNION ALL
    SELECT f.code_planning, _ot_fiche_date(f), coalesce(f.total_ht, 0) FROM _ot_fiches_hors_excel() f
  ), ots_m AS (
    SELECT o.*, coalesce(nullif(c.modele, ''), '(hors Planning)') AS modele, coalesce(c.fam, 'Autres') AS fam
      FROM ots o LEFT JOIN par_code c ON c.code = upper(btrim(o.code))
  ), moy AS (
    SELECT fam, avg(total) AS m FROM ots_m WHERE d > v_auj - 365 AND total > 0 GROUP BY fam
  ), moy_tout AS (SELECT avg(total) AS m FROM ots_m WHERE d > v_auj - 365 AND total > 0),
  fam_t AS (
    SELECT fam, count(*) FILTER (WHERE fin BETWEEN v_n_deb AND v_n_fin) AS t_n,
                count(*) FILTER (WHERE fin BETWEEN v_p_deb AND v_p_fin) AS t_p
      FROM prod GROUP BY fam
  ), fam_o AS (
    SELECT fam, count(*) FILTER (WHERE d BETWEEN v_n_deb AND v_n_fin) AS o_n, sum(total) FILTER (WHERE d BETWEEN v_n_deb AND v_n_fin) AS ca_n,
                count(*) FILTER (WHERE d BETWEEN v_p_deb AND v_p_fin) AS o_p, sum(total) FILTER (WHERE d BETWEEN v_p_deb AND v_p_fin) AS ca_p
      FROM ots_m GROUP BY fam
  ), mod_t AS (
    SELECT fam, modele, count(*) AS t_n FROM prod WHERE fin BETWEEN v_n_deb AND v_n_fin GROUP BY fam, modele
  ), mod_o AS (
    SELECT fam, modele, count(*) AS o_n, sum(total) AS ca_n FROM ots_m WHERE d BETWEEN v_n_deb AND v_n_fin GROUP BY fam, modele
  ), mods AS (
    SELECT coalesce(t.fam, o.fam) AS fam, coalesce(t.modele, o.modele) AS modele, coalesce(t.t_n, 0) AS t_n,
           coalesce(o.o_n, 0) AS o_n, coalesce(o.ca_n, 0) AS ca_n
      FROM mod_t t FULL JOIN mod_o o ON o.fam = t.fam AND o.modele = t.modele
  ), familles AS (
    SELECT f.fam, coalesce(t.t_n, 0) AS t_n, coalesce(t.t_p, 0) AS t_p, coalesce(o.o_n, 0) AS o_n, coalesce(o.ca_n, 0) AS ca_n,
           coalesce(o.o_p, 0) AS o_p, coalesce(o.ca_p, 0) AS ca_p
      FROM (SELECT unnest(ARRAY['Modules', 'Containers', 'Sanitaires', 'Établis', 'Autres']) AS fam) f
      LEFT JOIN fam_t t ON t.fam = f.fam LEFT JOIN fam_o o ON o.fam = f.fam
  ),
  -- En-cours (22/12, règle de Hugo) : matériels À CONTRÔLER, TERMINÉS (annoncés ou non) et PARTIS, sans facture
  -- enregistrée dans Facturation (ni « non facturé »), avec ou sans OT, hors « pas de facture attendue » (mêmes règles
  -- que la carte Facturation). « À facturer » forcé = toujours compté. À démarrer / en atelier ne comptent plus.
  cand AS (
    SELECT p.code, p.cle, p.modele, _stats_famille(p.modele) AS fam, p.chantier, p.agence, p.de_cote, p.rang, p.description,
           (p.fin AT TIME ZONE 'Europe/Paris')::date AS fin,
           CASE WHEN p.parti THEN 6 WHEN p.termine AND p.mail THEN 5 WHEN p.termine THEN 4 ELSE 3 END AS etape,
           (p.agence IS NULL OR upper(coalesce(p.chantier, '')) LIKE 'LIBRE%') AS sans_agence,
           fm.statut AS fst,
           _stats_ot_passage(p.code, p.debut, p.fin) AS ot_fait,
           so.code_planning IS NOT NULL AS pas_ot
      FROM planning_lignes p
      LEFT JOIN facturation_modules fm ON fm.code_planning = p.code
      LEFT JOIN ot_sans_ot so ON so.code_planning = p.code
     WHERE p.feuille = 'planning' AND p.code ~ '^[A-Z0-9]{4,6}$' AND (p.parti OR p.termine OR p.a_controler)
  ), parc AS (
    SELECT c.* FROM cand c
     WHERE c.fst IS DISTINCT FROM 'facture' AND c.fst IS DISTINCT FROM 'non_facture'
       AND (c.fst = 'a_facturer' OR _stats_sans_facture(c.pas_ot, c.chantier, c.modele, c.description, c.ot_fait) = '')
  ), parc_m AS (
    SELECT pa.*,
      coalesce(fi.mt, hi.mt, dv.mt, mo.m, mt.m, 0) AS montant,
      fi.statut AS fiche, (fi.envoye_le AT TIME ZONE 'Europe/Paris')::date AS envoye_le, cd.numero AS cde, cd.le AS cde_le,
      CASE WHEN fi.mt IS NOT NULL OR hi.mt IS NOT NULL THEN 'ot' WHEN dv.mt IS NOT NULL THEN 'devis' ELSE 'moyenne' END AS source
      FROM parc pa
      LEFT JOIN LATERAL (SELECT coalesce(f.total_ht, (_ot_totaux(f.id)->>'total')::numeric) AS mt, f.statut, f.envoye_le FROM ot_fiches f
                          WHERE f.code_planning = pa.code AND f.statut <> 'annulee' ORDER BY f.cree_le DESC LIMIT 1) fi ON true
      LEFT JOIN LATERAL (SELECT h.total AS mt FROM ot_historique h WHERE h.code_planning = pa.code ORDER BY h.date_fin DESC NULLS LAST LIMIT 1) hi ON true
      LEFT JOIN LATERAL (SELECT c.total_ht AS mt FROM chiffrages c WHERE upper(c.code_planning) = pa.code
                            AND c.statut NOT IN ('annule', 'refuse') ORDER BY c.cree_le DESC LIMIT 1) dv ON true
      LEFT JOIN LATERAL (SELECT c.numero, (c.cree_le AT TIME ZONE 'Europe/Paris')::date AS le FROM commandes_loxam c
                          WHERE upper(c.code_planning) = pa.code AND c.statut = 'validee' ORDER BY c.cree_le DESC LIMIT 1) cd ON true
      LEFT JOIN moy mo ON mo.fam = pa.fam
      CROSS JOIN moy_tout mt
  )
  SELECT jsonb_build_object(
    'annee', p_annee, 'au', v_n_fin, 'au_n1', v_p_fin,
    'mois', ot_tableau_bord()->'mois',
    'kpi', jsonb_build_object(
      'ca_n', (SELECT coalesce(sum(total), 0) FROM ots_m WHERE d BETWEEN v_n_deb AND v_n_fin),
      'ca_p', (SELECT coalesce(sum(total), 0) FROM ots_m WHERE d BETWEEN v_p_deb AND v_p_fin),
      'ot_n', (SELECT count(*) FROM ots_m WHERE d BETWEEN v_n_deb AND v_n_fin),
      'ot_p', (SELECT count(*) FROM ots_m WHERE d BETWEEN v_p_deb AND v_p_fin),
      'term_n', (SELECT count(*) FROM prod WHERE fin BETWEEN v_n_deb AND v_n_fin),
      'term_p', (SELECT count(*) FROM prod WHERE fin BETWEEN v_p_deb AND v_p_fin),
      'vd_n', (SELECT count(*) FROM lignes WHERE vd AND fin BETWEEN v_n_deb AND v_n_fin),
      'vd_p', (SELECT count(*) FROM lignes WHERE vd AND fin BETWEEN v_p_deb AND v_p_fin)),
    'familles', (SELECT jsonb_agg(jsonb_build_object('famille', f.fam, 'term_n', f.t_n, 'term_p', f.t_p, 'ot_n', f.o_n, 'ca_n', f.ca_n,
                    'ot_p', f.o_p, 'ca_p', f.ca_p,
                    'modeles', (SELECT coalesce(jsonb_agg(jsonb_build_object('modele', m.modele, 'term_n', m.t_n, 'ot_n', m.o_n, 'ca_n', m.ca_n)
                                                ORDER BY m.ca_n DESC, m.t_n DESC), '[]'::jsonb) FROM mods m WHERE m.fam = f.fam))
                  ORDER BY array_position(ARRAY['Modules', 'Containers', 'Sanitaires', 'Établis', 'Autres'], f.fam)) FROM familles f),
    'moyennes', (SELECT coalesce(jsonb_object_agg(fam, round(m)), '{}'::jsonb) FROM moy),
    'encours', (SELECT coalesce(jsonb_agg(jsonb_build_object('code', code, 'modele', modele, 'famille', fam, 'chantier', chantier,
                    'etape', etape, 'de_cote', de_cote, 'sans_agence', sans_agence, 'montant', round(montant, 2), 'source', source,
                    'fin', fin, 'ot_fait', ot_fait,
                    'fiche', fiche, 'envoye_le', envoye_le, 'cde', cde, 'cde_le', cde_le, 'pas_ot', pas_ot)
                  ORDER BY etape, fin NULLS LAST, rang), '[]'::jsonb) FROM parc_m),
    'partis_non_factures', '[]'::jsonb,
    'facture', _stats_facture(p_annee)
  ) INTO v_res;
  RETURN v_res;
END;
$function$;

-- Vente / destruction / tout « Pas d'OT » retirés des terminés (2026-12-22, migrations stats_termines puis stats_termines_pas_ot)
CREATE OR REPLACE FUNCTION public._stats_vente_destruction(p_motif text, p_detail text, p_chantier text, p_travaux text, p_ot boolean)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
  SELECT coalesce(p_motif, '') <> ''
      OR ch ~ '(RITCHIE|\mRBSA\M|\mBCBJ\M|\mDRCB\M)'
      OR (NOT coalesce(p_ot, false) AND (tr LIKE '%VENTE%' OR ch ~ '^0?102\M'))
  FROM (SELECT upper(coalesce(p_chantier, '')) AS ch, upper(coalesce(p_travaux, '')) AS tr) x;
$function$;
