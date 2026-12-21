CREATE OR REPLACE FUNCTION public.assurer_jours_feries(p_annee integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE p date;
BEGIN
  PERFORM public._exiger_admin_rh();
  IF p_annee < 2026 OR p_annee > extract(year from current_date)::int + 3 THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Année hors limites.');
  END IF;
  IF EXISTS (SELECT 1 FROM public.jours_feries_annees WHERE annee = p_annee) THEN
    RETURN jsonb_build_object('ok', true, 'nouveau', false);
  END IF;
  p := public._paques(p_annee);
  INSERT INTO public.jours_feries (date, libelle) VALUES
    (make_date(p_annee, 1, 1), 'Jour de l''an'), (p + 1, 'Lundi de Pâques'), (make_date(p_annee, 5, 1), 'Fête du travail'),
    (make_date(p_annee, 5, 8), 'Victoire 1945'), (p + 39, 'Ascension'), (p + 50, 'Lundi de Pentecôte'),
    (make_date(p_annee, 7, 14), 'Fête nationale'), (make_date(p_annee, 8, 15), 'Assomption'), (make_date(p_annee, 11, 1), 'Toussaint'),
    (make_date(p_annee, 11, 11), 'Armistice'), (make_date(p_annee, 12, 25), 'Noël')
  ON CONFLICT DO NOTHING;
  INSERT INTO public.jours_feries_annees (annee) VALUES (p_annee);
  PERFORM public._journal(NULL, 'Jours fériés ' || p_annee || ' ajoutés automatiquement');
  RETURN jsonb_build_object('ok', true, 'nouveau', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.authentifier_par_pin(p_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE
  v_employe employes%ROWTYPE;
BEGIN
  IF length(p_pin) <> 4 OR p_pin !~ '^[0-9]{4}$' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Format PIN invalide (4 chiffres attendus).');
  END IF;

  SELECT * INTO v_employe
  FROM employes
  WHERE actif = true
    AND supprime = false
    AND (date_sortie IS NULL OR date_sortie >= current_date)
    AND crypt(p_pin, pin_hash) = pin_hash
  LIMIT 1;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Code PIN incorrect.');
  END IF;

  RETURN jsonb_build_object(
    'ok',     true,
    'id',     v_employe.id,
    'nom',    v_employe.nom,
    'prenom', v_employe.prenom
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.chiffrage_a_faire_liste()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.le DESC), '[]'::jsonb) FROM chiffrage_a_faire a;
$function$;

CREATE OR REPLACE FUNCTION public.chiffrage_a_faire_marquer(p_lignes jsonb, p_origine text, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE n int;
BEGIN
  INSERT INTO chiffrage_a_faire (code_planning, modele, origine, par)
  SELECT upper(trim(x->>'code')),
         CASE WHEN x->>'modele' IN ('etabli', 'module', 'container') THEN x->>'modele' ELSE 'etabli' END,
         CASE WHEN p_origine = 'arrivee' THEN 'arrivee' ELSE 'production' END,
         p_par
  FROM jsonb_array_elements(coalesce(p_lignes, '[]'::jsonb)) x
  WHERE coalesce(trim(x->>'code'), '') <> ''
  ON CONFLICT (code_planning) DO UPDATE SET modele = EXCLUDED.modele;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN jsonb_build_object('ok', true, 'n', n);
END $function$;

CREATE OR REPLACE FUNCTION public.chiffrage_a_faire_retirer(p_codes text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE n int;
BEGIN
  DELETE FROM chiffrage_a_faire WHERE code_planning = ANY (SELECT upper(trim(c)) FROM unnest(p_codes) c);
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN jsonb_build_object('ok', true, 'n', n);
END $function$;

CREATE OR REPLACE FUNCTION public.chiffrage_commander(p_id bigint, p_commande text, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v chiffrages;
BEGIN
  SELECT * INTO v FROM chiffrages WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'message', 'Devis introuvable'); END IF;
  IF v.statut = 'commande' AND coalesce(v.commande_ref, '') NOT IN ('', btrim(p_commande)) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Devis ' || v.numero || ' déjà commandé (commande ' || v.commande_ref || ')');
  END IF;
  IF v.statut NOT IN ('brouillon', 'envoye', 'commande') THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Devis ' || v.numero || ' ' || v.statut);
  END IF;
  UPDATE chiffrages SET statut = 'commande', commande_ref = btrim(p_commande),
                        statut_par = coalesce(statut_par, p_par), statut_le = coalesce(statut_le, now())
   WHERE id = p_id RETURNING * INTO v;
  RETURN to_jsonb(v) || jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.chiffrage_decommander(p_commande text, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v chiffrages;
BEGIN
  UPDATE chiffrages SET statut = CASE WHEN envoye_le IS NOT NULL THEN 'envoye' ELSE 'brouillon' END,
                        commande_ref = NULL, statut_par = NULL, statut_le = NULL
   WHERE statut = 'commande' AND commande_ref = btrim(p_commande)
  RETURNING * INTO v;
  IF v.id IS NULL THEN RETURN jsonb_build_object('ok', true, 'aucun', true); END IF;
  RETURN to_jsonb(v) || jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.chiffrage_enregistrer(p jsonb, p_par text, p_admin boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_id      bigint := nullif(p->>'id', '')::bigint;
  v_code    text   := upper(btrim(coalesce(p->>'code_planning', '')));
  v_modele  text   := coalesce(nullif(btrim(p->>'modele'), ''), 'etabli');
  v_old     chiffrages;
  v_forces  jsonb  := '{}'::jsonb;
  v_lignes  jsonb;
  v_mo      numeric(12,2);
  v_pc      numeric(12,2);
  v_ht      numeric(12,2);
  v_tva     numeric(12,2);
  v_taux    numeric(5,2) := 20;
  v_indice  text := '';
  v_num     text;
  v_an      text := to_char(now() AT TIME ZONE 'Europe/Paris', 'YYYY');
  v_n       int;
  v_row     chiffrages;
  v_change  boolean;
BEGIN
  IF v_code !~ '^[A-Z0-9]{4,12}$' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Code matériel invalide : « ' || v_code || ' »');
  END IF;
  IF v_modele NOT IN ('etabli', 'module', 'container') THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Type de devis inconnu : ' || v_modele);
  END IF;
  IF v_id IS NOT NULL THEN
    SELECT * INTO v_old FROM chiffrages WHERE id = v_id FOR UPDATE;
    IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'message', 'Devis introuvable'); END IF;
  END IF;

  -- Prix forcés : ceux envoyés par un administrateur ; sinon ceux déjà enregistrés sur le devis
  IF coalesce(p_admin, false) THEN
    SELECT coalesce(jsonb_object_agg(e->>'lettre', jsonb_build_object(
             'mo', CASE WHEN jsonb_typeof(e->'prix_mo') = 'number' AND (e->>'prix_mo')::numeric >= 0 THEN e->'prix_mo' END,
             'pc', CASE WHEN jsonb_typeof(e->'prix_piece') = 'number' AND (e->>'prix_piece')::numeric >= 0 THEN e->'prix_piece' END)), '{}'::jsonb)
      INTO v_forces
      FROM jsonb_array_elements(coalesce(p->'lignes', '[]'::jsonb)) e
     WHERE jsonb_typeof(e->'prix_mo') = 'number' OR jsonb_typeof(e->'prix_piece') = 'number';
  ELSIF v_old.id IS NOT NULL THEN
    SELECT coalesce(jsonb_object_agg(l->>'lettre', jsonb_build_object(
             'mo', CASE WHEN coalesce((l->>'force_mo')::boolean, false) THEN l->'prix_mo' END,
             'pc', CASE WHEN coalesce((l->>'force_pc')::boolean, false) THEN l->'prix_piece' END)), '{}'::jsonb)
      INTO v_forces
      FROM jsonb_array_elements(v_old.lignes) l
     WHERE coalesce((l->>'force_mo')::boolean, false) OR coalesce((l->>'force_pc')::boolean, false);
  END IF;

  -- Lignes cochées, aux prix appliqués (forcé, sinon tarif actuel), dans l'ordre de la grille
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'lettre', x.lettre, 'intitule', x.intitule, 'prix_mo', x.pm, 'prix_piece', x.pp,
           'mo', x.mo AND x.pm > 0, 'pc', x.pc AND x.pp > 0,
           'montant', (CASE WHEN x.mo THEN x.pm ELSE 0 END) + (CASE WHEN x.pc THEN x.pp ELSE 0 END),
           'force_mo', x.pm <> x.gm, 'force_pc', x.pp <> x.gp)
           ORDER BY x.ordre, x.lettre), '[]'::jsonb),
         coalesce(sum(CASE WHEN x.mo THEN x.pm ELSE 0 END), 0),
         coalesce(sum(CASE WHEN x.pc THEN x.pp ELSE 0 END), 0)
    INTO v_lignes, v_mo, v_pc
    FROM (SELECT s.lettre, s.mo, s.pc, f.intitule, f.ordre,
                 round(coalesce(f.mo, 0), 2) AS gm, round(coalesce(f.prix_piece, 0), 2) AS gp,
                 round(coalesce(CASE WHEN jsonb_typeof(v_forces->s.lettre->'mo') = 'number' THEN (v_forces->s.lettre->>'mo')::numeric END, f.mo, 0), 2) AS pm,
                 round(coalesce(CASE WHEN jsonb_typeof(v_forces->s.lettre->'pc') = 'number' THEN (v_forces->s.lettre->>'pc')::numeric END, f.prix_piece, 0), 2) AS pp
            FROM (SELECT btrim(e->>'lettre') AS lettre,
                         coalesce((e->>'mo')::boolean, false) AS mo,
                         coalesce((e->>'pc')::boolean, false) AS pc
                    FROM jsonb_array_elements(coalesce(p->'lignes', '[]'::jsonb)) e) s
            JOIN ot_forfaits f ON f.lettre = s.lettre AND f.type = v_modele) x
   WHERE (x.mo AND x.pm > 0) OR (x.pc AND x.pp > 0);

  v_ht  := v_mo + v_pc;
  IF v_ht <= 0 THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Aucune opération cochée');
  END IF;
  v_tva := round(v_ht * v_taux / 100, 2);

  IF v_id IS NOT NULL THEN
    IF v_old.statut NOT IN ('brouillon', 'envoye') THEN
      RETURN jsonb_build_object('ok', false, 'message', 'Devis ' || v_old.numero || ' ' || CASE v_old.statut WHEN 'envoye' THEN 'envoyé' WHEN 'commande' THEN 'commandé' WHEN 'refuse' THEN 'refusé' WHEN 'annule' THEN 'annulé' ELSE v_old.statut END || ' : il ne se modifie plus');
    END IF;
    IF upper(v_old.code_planning) <> v_code THEN
      RETURN jsonb_build_object('ok', false, 'message', 'Le matériel d''un devis ne se change pas');
    END IF;
    v_indice := v_old.indice;
    -- Chiffrage changé ? (comparé sans les marques force_mo / force_pc, absentes des devis d'avant le 03/12)
    v_change := (SELECT coalesce(jsonb_agg(l - 'force_mo' - 'force_pc'), '[]'::jsonb) FROM jsonb_array_elements(v_old.lignes) l)
                  <> (SELECT coalesce(jsonb_agg(l - 'force_mo' - 'force_pc'), '[]'::jsonb) FROM jsonb_array_elements(v_lignes) l)
                OR coalesce(v_old.remarque, '') <> coalesce(btrim(p->>'remarque'), '');
    IF v_old.statut = 'envoye' AND v_change THEN
      v_indice := CASE WHEN v_old.indice = '' THEN 'B' ELSE chr(ascii(v_old.indice) + 1) END;
    END IF;
    UPDATE chiffrages SET
        numero_parc   = coalesce(nullif(btrim(p->>'numero_parc'), ''), numero_parc),
        type_materiel = coalesce(nullif(btrim(p->>'type_materiel'), ''), type_materiel),
        agence        = coalesce(nullif(btrim(p->>'agence'), ''), agence),
        remarque      = nullif(btrim(coalesce(p->>'remarque', '')), ''),
        lignes = v_lignes, total_mo = v_mo, total_pieces = v_pc, total_ht = v_ht,
        taux_tva = v_taux, total_tva = v_tva, total_ttc = v_ht + v_tva,
        indice = v_indice,
        statut = CASE WHEN v_indice <> v_old.indice THEN 'brouillon' ELSE v_old.statut END,
        pdf    = CASE WHEN NOT v_change THEN v_old.pdf ELSE NULL END,
        modifie_par = p_par, modifie_le = now()
      WHERE id = v_id RETURNING * INTO v_row;
    RETURN to_jsonb(v_row) || jsonb_build_object('ok', true, 'nouvel_indice', v_indice <> v_old.indice);
  END IF;

  SELECT * INTO v_old FROM chiffrages WHERE upper(code_planning) = v_code AND statut IN ('brouillon', 'envoye') LIMIT 1;
  IF FOUND THEN
    RETURN jsonb_build_object('ok', false, 'conflit', true, 'id', v_old.id,
      'message', 'Un devis est déjà en cours pour ' || v_code || ' : ' || v_old.numero);
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('chiffrages_numero'));
  SELECT coalesce(max(substring(numero FROM '^DEV-\d{4}-(\d+)$')::int), 0) + 1 INTO v_n
    FROM chiffrages WHERE numero LIKE 'DEV-' || v_an || '-%';
  v_num := 'DEV-' || v_an || '-' || lpad(v_n::text, 3, '0');

  INSERT INTO chiffrages (numero, code_planning, numero_parc, type_materiel, modele, agence, remarque,
                          lignes, total_mo, total_pieces, total_ht, taux_tva, total_tva, total_ttc,
                          cree_par, modifie_par)
  VALUES (v_num, v_code, nullif(btrim(coalesce(p->>'numero_parc', '')), ''),
          nullif(btrim(coalesce(p->>'type_materiel', '')), ''), v_modele,
          nullif(btrim(coalesce(p->>'agence', '')), ''), nullif(btrim(coalesce(p->>'remarque', '')), ''),
          v_lignes, v_mo, v_pc, v_ht, v_taux, v_tva, v_ht + v_tva, p_par, p_par)
  RETURNING * INTO v_row;
  RETURN to_jsonb(v_row) || jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.chiffrage_pdf(p_id bigint, p_pdf jsonb)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  UPDATE chiffrages SET pdf = p_pdf WHERE id = p_id RETURNING to_jsonb(chiffrages.*) || jsonb_build_object('ok', true);
$function$;

CREATE OR REPLACE FUNCTION public.chiffrage_statut(p_id bigint, p_statut text, p_par text, p_motif text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v chiffrages;
BEGIN
  SELECT * INTO v FROM chiffrages WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'message', 'Devis introuvable'); END IF;
  IF NOT (
       (p_statut = 'envoye'   AND v.statut IN ('brouillon', 'envoye'))
    OR (p_statut = 'commande' AND v.statut IN ('brouillon', 'envoye'))
    OR (p_statut = 'refuse'   AND v.statut = 'envoye')
    OR (p_statut = 'annule'   AND v.statut IN ('brouillon', 'envoye'))
  ) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Devis ' || v.numero || ' ' || CASE v.statut WHEN 'envoye' THEN 'envoyé' WHEN 'commande' THEN 'commandé' WHEN 'refuse' THEN 'refusé' WHEN 'annule' THEN 'annulé' ELSE v.statut END || ' : passage à « ' || CASE p_statut WHEN 'envoye' THEN 'envoyé' WHEN 'commande' THEN 'commandé' WHEN 'refuse' THEN 'refusé' WHEN 'annule' THEN 'annulé' ELSE p_statut END || ' » impossible');
  END IF;
  IF p_statut = 'envoye' AND v.pdf IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Devis ' || v.numero || ' sans PDF : l''enregistrer d''abord');
  END IF;
  IF p_statut = 'envoye' THEN
    UPDATE chiffrages SET statut = 'envoye', envoye_par = p_par, envoye_le = now() WHERE id = p_id RETURNING * INTO v;
  ELSE
    UPDATE chiffrages SET statut = p_statut, statut_par = p_par, statut_le = now(),
                          motif = nullif(btrim(coalesce(p_motif, '')), '')
     WHERE id = p_id RETURNING * INTO v;
  END IF;
  IF p_statut = 'commande' AND v.modele <> 'etabli' THEN
    UPDATE ot_fiches SET chiffrage_id = v.id, modifie_le = clock_timestamp()
     WHERE upper(btrim(code_planning)) = upper(btrim(v.code_planning)) AND modele <> 'etabli'
       AND chiffrage_id IS NULL AND statut IN ('brouillon', 'a_valider');
  END IF;
  RETURN to_jsonb(v) || jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.chiffrages_liste()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce(jsonb_agg(to_jsonb(c) ORDER BY c.id DESC), '[]'::jsonb) FROM chiffrages c;
$function$;

CREATE OR REPLACE FUNCTION public.cloturer_mois(p_mois date, p_resume text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE m date := date_trunc('month', p_mois)::date; d date;
BEGIN
  PERFORM public._exiger_admin_rh();
  IF (m + interval '1 month')::date > current_date THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Ce mois n''est pas terminé : il pourra être clôturé à partir du ' || to_char(m + interval '1 month', 'DD/MM/YYYY') || '.');
  END IF;
  SELECT debut_pointage INTO d FROM public.rh_parametres_temps WHERE id;
  IF d IS NOT NULL AND (m + interval '1 month' - interval '1 day')::date < d THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Ce mois est antérieur à la mise en service du pointage : rien à clôturer.');
  END IF;
  INSERT INTO public.mois_clotures (mois, cloture, cloture_le, cloture_par)
  VALUES (m, true, now(), public._auteur_rh())
  ON CONFLICT (mois) DO UPDATE SET cloture = true, cloture_le = now(), cloture_par = EXCLUDED.cloture_par;
  PERFORM public._journal(NULL, 'Mois de ' || to_char(m, 'MM/YYYY') || ' verrouillé' || coalesce(' — ' || p_resume, ''));
  RETURN jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.commande_annuler(p_id bigint, p_motif text, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_row commandes_loxam;
BEGIN
  IF btrim(coalesce(p_motif, '')) = '' THEN RETURN jsonb_build_object('ok', false, 'message', 'Motif obligatoire'); END IF;
  UPDATE commandes_loxam
     SET statut = 'annulee', motif_annulation = btrim(p_motif), annule_par = nullif(btrim(p_par), ''), annule_le = now()
   WHERE id = p_id AND statut <> 'annulee'
  RETURNING * INTO v_row;
  IF v_row.id IS NULL THEN RETURN jsonb_build_object('ok', false, 'message', 'Commande introuvable ou déjà annulée'); END IF;
  RETURN jsonb_build_object('ok', true, 'commande', to_jsonb(v_row));
END;
$function$;

CREATE OR REPLACE FUNCTION public.commande_enregistrer(p jsonb, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_num text := btrim(coalesce(p->>'numero', ''));
  v_row commandes_loxam;
  v_d   date;
BEGIN
  IF v_num = '' OR v_num !~ '^[0-9A-Za-z-]{4,20}$' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'N° de commande invalide : « ' || v_num || ' »');
  END IF;
  IF EXISTS (SELECT 1 FROM commandes_loxam WHERE numero = v_num AND statut <> 'annulee') THEN
    RETURN jsonb_build_object('ok', false, 'deja', true, 'message', 'Commande n° ' || v_num || ' déjà enregistrée');
  END IF;
  INSERT INTO commandes_loxam (numero, date_commande, quantite, libelle, total_ht, affaire, ref_module, destination,
                               client, adresse, date_souhaitee, code_planning, ot_numero, ot_total, verif_prix,
                               source, pdf, saisi_par)
  VALUES (v_num,
          nullif(p->>'date_commande', '')::date,
          nullif(p->>'quantite', '')::numeric,
          nullif(btrim(p->>'libelle'), ''),
          nullif(p->>'total_ht', '')::numeric,
          nullif(btrim(p->>'affaire'), ''),
          nullif(btrim(p->>'ref_module'), ''),
          nullif(btrim(p->>'destination'), ''),
          nullif(btrim(p->>'client'), ''),
          nullif(btrim(p->>'adresse'), ''),
          nullif(p->>'date_souhaitee', '')::date,
          nullif(upper(btrim(p->>'code_planning')), ''),
          nullif(btrim(p->>'ot_numero'), ''),
          nullif(p->>'ot_total', '')::numeric,
          nullif(btrim(p->>'verif_prix'), ''),
          CASE WHEN p->>'source' IN ('texte', 'ocr', 'manuel') THEN p->>'source' ELSE 'texte' END,
          CASE WHEN jsonb_typeof(p->'pdf') = 'object' THEN p->'pdf' END,
          nullif(btrim(p_par), ''))
  RETURNING * INTO v_row;
  RETURN jsonb_build_object('ok', true, 'commande', to_jsonb(v_row));
END;
$function$;

CREATE OR REPLACE FUNCTION public.commande_modifier(p_id bigint, p jsonb, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_row     commandes_loxam;
  v_affaire text := upper(btrim(coalesce(p->>'affaire', '')));
  v_client  text := btrim(coalesce(p->>'client', ''));
  v_dc      date;
  v_ds      date;
BEGIN
  SELECT * INTO v_row FROM commandes_loxam WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'message', 'Commande introuvable'); END IF;
  IF v_row.statut = 'annulee' THEN RETURN jsonb_build_object('ok', false, 'message', 'Commande annulée : non modifiable'); END IF;
  IF v_affaire <> '' AND v_affaire !~ '^\d{4}-[A-Z]*\d{1,5}$' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'N° d''affaire attendu sous la forme 2026-098 ou 2026-CONTA071 : « ' || v_affaire || ' »');
  END IF;
  IF v_client ~ '^\d{1,4}$' THEN v_client := lpad(v_client, 4, '0'); END IF;
  IF v_client <> '' AND v_client !~ '^\d{4}$' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Agence attendue sur 4 chiffres : « ' || v_client || ' »');
  END IF;
  BEGIN
    v_dc := nullif(btrim(coalesce(p->>'date_commande', '')), '')::date;
    v_ds := nullif(btrim(coalesce(p->>'date_souhaitee', '')), '')::date;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Date illisible');
  END;
  UPDATE commandes_loxam
     SET affaire = nullif(v_affaire, ''), client = nullif(v_client, ''),
         date_commande = v_dc, date_souhaitee = v_ds,
         modifie_par = nullif(btrim(coalesce(p_par, '')), ''), modifie_le = now()
   WHERE id = p_id
  RETURNING * INTO v_row;
  RETURN jsonb_build_object('ok', true, 'commande', to_jsonb(v_row));
END;
$function$;

CREATE OR REPLACE FUNCTION public.commandes_ebp_marquer(p_ids bigint[], p_par text)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  WITH m AS (
    UPDATE commandes_loxam SET ebp_le = now(), ebp_par = nullif(btrim(p_par), '')
     WHERE id = ANY (coalesce(p_ids, '{}'::bigint[])) AND statut <> 'annulee'
    RETURNING id)
  SELECT jsonb_build_object('ok', true, 'nb', (SELECT count(*) FROM m));
$function$;

CREATE OR REPLACE FUNCTION public.commandes_liste()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce(jsonb_agg(to_jsonb(c) ORDER BY c.id DESC), '[]'::jsonb)
    FROM commandes_loxam c
   WHERE (c.statut <> 'annulee' AND c.ebp_le IS NULL)
      OR c.id IN (SELECT id FROM commandes_loxam ORDER BY id DESC LIMIT 200);
$function$;

CREATE OR REPLACE FUNCTION public.commandes_verifier(p_lignes jsonb)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'numero', l.numero,
           'deja', (SELECT jsonb_build_object('id', c.id, 'code', c.code_planning, 'le', c.cree_le, 'par', c.saisi_par)
                      FROM commandes_loxam c WHERE c.numero = l.numero AND c.statut <> 'annulee' LIMIT 1),
           'autres', (SELECT coalesce(jsonb_agg(c.numero ORDER BY c.id), '[]'::jsonb)
                        FROM commandes_loxam c
                       WHERE l.code <> '' AND upper(c.code_planning) = upper(l.code)
                         AND c.statut <> 'annulee' AND c.numero <> l.numero),
           'ot', public._commande_ot(l.code, l.ref),
           'devis', public._commande_devis(l.code, l.ref)
         ) ORDER BY l.ord), '[]'::jsonb)
    FROM (SELECT ord,
                 btrim(coalesce(e->>'numero', '')) AS numero,
                 btrim(coalesce(e->>'ref_module', '')) AS ref,
                 btrim(coalesce(e->>'code', '')) AS code
            FROM jsonb_array_elements(coalesce(p_lignes, '[]'::jsonb)) WITH ORDINALITY AS t(e, ord)) l;
$function$;

CREATE OR REPLACE FUNCTION public.creer_externe_rh(p_nom text, p_prenom text, p_notes text, p_adresse text, p_telephone_perso text, p_email_perso text, p_motif text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE v_id uuid; v_doublon text;
BEGIN
  PERFORM public._exiger_admin_rh();
  p_nom := trim(coalesce(p_nom, '')); p_prenom := trim(coalesce(p_prenom, ''));
  IF p_nom = '' OR p_prenom = '' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Nom et prénom requis.');
  END IF;
  IF coalesce(trim(p_motif), '') = '' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Le motif est obligatoire.');
  END IF;
  SELECT prenom || ' ' || nom INTO v_doublon FROM public.employes
   WHERE NOT supprime AND unaccent(lower(nom)) = unaccent(lower(p_nom)) AND unaccent(lower(prenom)) = unaccent(lower(p_prenom))
   LIMIT 1;
  IF v_doublon IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'message', v_doublon || ' existe déjà : ouvrez sa fiche, onglet Accès & badge.');
  END IF;
  INSERT INTO public.employes (nom, prenom, notes, adresse, telephone_perso, email_perso, actif, acces_externe)
  VALUES (p_nom, p_prenom, nullif(trim(coalesce(p_notes, '')), ''), nullif(trim(coalesce(p_adresse, '')), ''),
          nullif(trim(coalesce(p_telephone_perso, '')), ''), nullif(trim(coalesce(p_email_perso, '')), ''), false, true)
  RETURNING id INTO v_id;
  PERFORM public._journal(v_id, 'Accès externe accordé à ' || p_prenom || ' ' || p_nom || ' (personne externe créée)', p_motif);
  RETURN jsonb_build_object('ok', true, 'id', v_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.creer_jeton_widget()
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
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
END $function$;

CREATE OR REPLACE FUNCTION public.debloquer_pin_kiosque()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM _exiger_admin_rh();
  INSERT INTO pin_essais (auth_user_id, resultat)
  SELECT DISTINCT auth_user_id, 'deblocage' FROM pin_essais WHERE at >= now() - interval '1 day';
  PERFORM _journal(NULL, 'PIN kiosque débloqué', NULL);
  RETURN jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.definir_acces_externe(p_employe_id uuid, p_externe boolean, p_motif text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE e record; v_corbeille boolean;
BEGIN
  PERFORM public._exiger_admin_rh();
  IF coalesce(trim(p_motif), '') = '' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Le motif est obligatoire.');
  END IF;
  SELECT id, prenom, nom, acces_externe, supprime, classe_num, is_rh_admin INTO e FROM public.employes WHERE id = p_employe_id FOR UPDATE;
  IF e.id IS NULL OR e.supprime THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Salarié introuvable.');
  END IF;
  IF e.acces_externe = p_externe THEN
    RETURN jsonb_build_object('ok', false, 'message', CASE WHEN p_externe THEN 'L''accès externe est déjà accordé.' ELSE 'Pas d''accès externe à retirer.' END);
  END IF;
  -- Sans fiche RH, une personne externe n'a plus de raison d'être une fois l'accès retiré.
  v_corbeille := NOT p_externe AND e.classe_num IS NULL AND NOT e.is_rh_admin;
  PERFORM public._journal(p_employe_id,
    CASE WHEN p_externe THEN 'Accès externe accordé à ' ELSE 'Accès externe retiré à ' END || e.prenom || ' ' || e.nom
    || CASE WHEN v_corbeille THEN ' (mis à la corbeille)' ELSE '' END, p_motif);
  UPDATE public.employes SET acces_externe = p_externe, supprime = supprime OR v_corbeille, updated_at = now() WHERE id = p_employe_id;
  RETURN jsonb_build_object('ok', true, 'corbeille', v_corbeille);
END;
$function$;

CREATE OR REPLACE FUNCTION public.definir_admin_rh(p_employe_id uuid, p_admin boolean, p_motif text)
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
  SELECT id, prenom, nom, is_rh_admin, auth_user_id, supprime INTO e FROM public.employes WHERE id = p_employe_id FOR UPDATE;
  IF e.id IS NULL OR e.supprime THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Salarié introuvable.');
  END IF;
  IF e.is_rh_admin = p_admin THEN
    RETURN jsonb_build_object('ok', false, 'message', CASE WHEN p_admin THEN 'Déjà administrateur RH.' ELSE 'N''est pas administrateur RH.' END);
  END IF;
  IF p_admin AND e.auth_user_id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Pas de compte de connexion : active d''abord l''accès portail dans sa fiche.');
  END IF;
  IF NOT p_admin AND NOT EXISTS (
    SELECT 1 FROM public.employes
    WHERE id <> p_employe_id AND is_rh_admin AND supprime = false AND auth_user_id IS NOT NULL) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Il doit toujours rester au moins un administrateur RH : nommes-en un autre avant de retirer celui-ci.');
  END IF;
  -- Journal avant la mise à jour : l'auteur est encore résolu si l'admin se retire lui-même.
  PERFORM public._journal(p_employe_id,
    CASE WHEN p_admin THEN 'Droit administrateur RH accordé à ' ELSE 'Droit administrateur RH retiré à ' END || e.prenom || ' ' || e.nom, p_motif);
  UPDATE public.employes SET is_rh_admin = p_admin, updated_at = now() WHERE id = p_employe_id;
  RETURN jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.definir_debut_pointage(p_date date, p_motif text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE o date; m date;
BEGIN
  PERFORM public._exiger_admin_rh();
  IF coalesce(trim(p_motif), '') = '' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Le motif est obligatoire.');
  END IF;
  IF p_date IS NOT NULL AND (p_date < date '2026-01-01' OR p_date > current_date + 365) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Date hors limites.');
  END IF;
  SELECT debut_pointage INTO o FROM public.rh_parametres_temps WHERE id;
  SELECT min(mois) INTO m FROM public.mois_clotures
   WHERE cloture AND (mois + interval '1 month' - interval '1 day')::date
         >= coalesce(least(o, p_date), o, p_date, date '2000-01-01');
  IF m IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'message',
      'Le mois de ' || to_char(m, 'MM/YYYY') || ' est verrouillé : changer la date modifierait ses heures. Déverrouille-le d''abord.');
  END IF;
  IF o IS NOT DISTINCT FROM p_date THEN
    RETURN jsonb_build_object('ok', false, 'message', 'La date n''a pas changé.');
  END IF;
  UPDATE public.rh_parametres_temps SET debut_pointage = p_date WHERE id;
  PERFORM public._journal(NULL, 'Mise en service du pointage : '
    || coalesce(public._fmt_jour(o), 'non fixée') || ' → ' || coalesce(public._fmt_jour(p_date), 'non fixée'), p_motif);
  RETURN jsonb_build_object('ok', true);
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

CREATE OR REPLACE FUNCTION public.definir_statut_jour(p_employe_id uuid, p_date date, p_statut text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
BEGIN
  PERFORM public._exiger_admin_rh();
  IF p_statut NOT IN ('ferie', 'non_travaille') THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Statut invalide.');
  END IF;
  IF public._semaine_est_verrouillee(p_employe_id, p_date) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Semaine verrouillée — déverrouillez-la avant de modifier ce jour.');
  END IF;
  INSERT INTO public.jours_statut (employe_id, date, statut)
  VALUES (p_employe_id, p_date, p_statut)
  ON CONFLICT (employe_id, date) DO UPDATE SET statut = EXCLUDED.statut, created_at = now();
  RETURN jsonb_build_object('ok', true);
END;
$function$;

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

CREATE OR REPLACE FUNCTION public.detecter_anomalies_oubli_sortie()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_count integer;
BEGIN
  PERFORM public._exiger_admin_rh();
  UPDATE heures_journalieres
  SET statut     = 'ANOMALIE',
      updated_at = now()
  WHERE date = current_date - 1
    AND statut IN ('EN_SERVICE', 'EN_PAUSE')
    AND heure_sortie IS NULL;

  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;  -- nombre d'anomalies créées
END;
$function$;

CREATE OR REPLACE FUNCTION public.deverrouiller_semaine(p_employe_id uuid, p_semaine_debut date, p_motif text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$ BEGIN RETURN public.deverrouiller_semaine_pour(ARRAY[p_employe_id], p_semaine_debut, coalesce(nullif(trim(p_motif), ''), 'Déverrouillage depuis l''ancien onglet Contrôle')); END; $function$;

CREATE OR REPLACE FUNCTION public.deverrouiller_semaine_pour(p_employes uuid[], p_semaine_debut date, p_motif text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE n int;
BEGIN
  PERFORM public._exiger_admin_rh();
  IF coalesce(trim(p_motif), '') = '' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Un motif est obligatoire pour déverrouiller.');
  END IF;
  DELETE FROM public.semaines_validees WHERE employe_id = ANY (p_employes) AND semaine_debut = p_semaine_debut;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n > 0 THEN
    PERFORM public._rouvrir_mois_de_semaine(p_semaine_debut, p_motif);
    PERFORM public._journal(CASE WHEN array_length(p_employes, 1) = 1 THEN p_employes[1] END,
      'Semaine S' || extract(week from p_semaine_debut)::int || ' déverrouillée'
      || CASE WHEN array_length(p_employes, 1) = 1 THEN '' ELSE ' pour ' || n || ' salarié(s)' END, p_motif);
  END IF;
  RETURN jsonb_build_object('ok', true, 'n', n);
END;
$function$;

CREATE OR REPLACE FUNCTION public.dissocier_badge_nfc(p_employe_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
BEGIN
  PERFORM public._exiger_admin_rh();
  UPDATE employes SET nfc_uid = NULL, updated_at = now() WHERE id = p_employe_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Salarié introuvable.');
  END IF;

  RETURN jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.effacer_statut_jour(p_employe_id uuid, p_date date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
BEGIN
  PERFORM public._exiger_admin_rh();
  IF public._semaine_est_verrouillee(p_employe_id, p_date) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Semaine verrouillée — déverrouillez-la avant de modifier ce jour.');
  END IF;
  DELETE FROM public.jours_statut WHERE employe_id = p_employe_id AND date = p_date;
  RETURN jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.emettre_signal_nfc(p_event text, p_payload jsonb DEFAULT '{}'::jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
BEGIN
  PERFORM realtime.send(p_payload, p_event, 'nfc-badge-scans', false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.employes_broadcast_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE
  v_row employes;
BEGIN
  v_row := COALESCE(NEW, OLD);
  PERFORM realtime.send(
    jsonb_build_object('op', TG_OP, 'id', v_row.id),
    'employes_changed',
    'employes-changes',
    false
  );
  RETURN NULL;
END;
$function$;

CREATE OR REPLACE FUNCTION public.enregistrer_jour_ferie(p_date date, p_libelle text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
BEGIN
  PERFORM public._exiger_admin_rh();
  IF coalesce(trim(p_libelle), '') = '' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Nom du jour férié requis.');
  END IF;
  INSERT INTO public.jours_feries (date, libelle) VALUES (p_date, trim(p_libelle))
  ON CONFLICT (date) DO UPDATE SET libelle = EXCLUDED.libelle;
  PERFORM public._journal(NULL, 'Jour férié ajouté — ' || trim(p_libelle) || ' le ' || public._fmt_jour(p_date));
  RETURN jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.enregistrer_parametres_temps(p_semaine_cheval text, p_heures_ref numeric, p_heures_25 numeric, p_cp_annuels numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE o public.rh_parametres_temps%ROWTYPE; v text := '';
BEGIN
  PERFORM public._exiger_admin_rh();
  IF p_semaine_cheval NOT IN ('fin','debut') OR p_heures_ref <= 0 OR p_heures_25 < 0 OR p_cp_annuels <= 0 THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Valeurs invalides.');
  END IF;
  SELECT * INTO o FROM public.rh_parametres_temps WHERE id;
  UPDATE public.rh_parametres_temps SET semaine_cheval = p_semaine_cheval, heures_ref = p_heures_ref,
    heures_25 = p_heures_25, cp_annuels = p_cp_annuels WHERE id;
  IF o.semaine_cheval <> p_semaine_cheval THEN v := v || 'semaines à cheval → mois de ' || CASE p_semaine_cheval WHEN 'fin' THEN 'fin' ELSE 'début' END || '; '; END IF;
  IF o.heures_ref <> p_heures_ref THEN v := v || 'durée de référence ' || o.heures_ref || ' → ' || p_heures_ref || ' h; '; END IF;
  IF o.heures_25 <> p_heures_25 THEN v := v || 'heures à 25 % ' || o.heures_25 || ' → ' || p_heures_25 || ' h; '; END IF;
  IF o.cp_annuels <> p_cp_annuels THEN v := v || 'CP acquis ' || o.cp_annuels || ' → ' || p_cp_annuels || ' j/an; '; END IF;
  IF v <> '' THEN PERFORM public._journal(NULL, 'Paramètres temps de travail : ' || rtrim(v, '; ')); END IF;
  RETURN jsonb_build_object('ok', true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.enregistrer_voyage(p_numero_lv text, p_type text, p_destination text, p_doc_annexe text, p_commande text, p_commentaire text, p_poids numeric, p_ml numeric, p_grutage boolean, p_transporteur text, p_parti boolean DEFAULT false, p_marchandises_desc text DEFAULT NULL::text, p_destination_adresse text DEFAULT NULL::text, p_conducteur text DEFAULT NULL::text, p_immat_moteur text DEFAULT NULL::text, p_immat_semi text DEFAULT NULL::text, p_expediteur text DEFAULT NULL::text, p_convoi boolean DEFAULT false, p_pdf_url text DEFAULT NULL::text, p_date_creation timestamp with time zone DEFAULT NULL::timestamp with time zone, p_destination_lat numeric DEFAULT NULL::numeric, p_destination_lon numeric DEFAULT NULL::numeric, p_livraison_prevue date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
BEGIN
  IF p_numero_lv IS NULL OR length(trim(p_numero_lv)) = 0 THEN
    RETURN jsonb_build_object('ok', false, 'message', 'numero_lv manquant');
  END IF;

  INSERT INTO voyages (numero_lv, type, date_creation, destination, commentaire, poids, ml, grutage, transporteur, parti, parti_le, marchandises_desc, destination_adresse, destination_lat, destination_lon, livraison_prevue)
  VALUES (p_numero_lv, COALESCE(NULLIF(p_type, ''), 'LV'), COALESCE(p_date_creation, now()), p_destination, NULLIF(p_commentaire, ''),
          p_poids, p_ml, COALESCE(p_grutage, false), NULLIF(p_transporteur, ''),
          COALESCE(p_parti, false), CASE WHEN COALESCE(p_parti, false) THEN now() ELSE NULL END,
          NULLIF(p_marchandises_desc, ''), NULLIF(p_destination_adresse, ''), p_destination_lat, p_destination_lon, p_livraison_prevue)
  ON CONFLICT (numero_lv) DO UPDATE SET
    type                = EXCLUDED.type,
    date_creation       = EXCLUDED.date_creation,
    destination         = EXCLUDED.destination,
    commentaire         = EXCLUDED.commentaire,
    poids               = EXCLUDED.poids,
    ml                  = EXCLUDED.ml,
    grutage             = EXCLUDED.grutage,
    transporteur        = EXCLUDED.transporteur,
    marchandises_desc   = EXCLUDED.marchandises_desc,
    destination_adresse = EXCLUDED.destination_adresse,
    destination_lat     = EXCLUDED.destination_lat,
    destination_lon     = EXCLUDED.destination_lon,
    livraison_prevue    = EXCLUDED.livraison_prevue;

  INSERT INTO voyages_internes (numero_lv, doc_annexe, commande, conducteur, immat_moteur, immat_semi, expediteur, convoi, pdf_url)
  VALUES (p_numero_lv, NULLIF(p_doc_annexe, ''), NULLIF(p_commande, ''), NULLIF(p_conducteur, ''),
          NULLIF(p_immat_moteur, ''), NULLIF(p_immat_semi, ''), NULLIF(p_expediteur, ''),
          COALESCE(p_convoi, false), NULLIF(p_pdf_url, ''))
  ON CONFLICT (numero_lv) DO UPDATE SET
    doc_annexe   = EXCLUDED.doc_annexe,
    commande     = EXCLUDED.commande,
    conducteur   = EXCLUDED.conducteur,
    immat_moteur = EXCLUDED.immat_moteur,
    immat_semi   = EXCLUDED.immat_semi,
    expediteur   = EXCLUDED.expediteur,
    convoi       = EXCLUDED.convoi,
    pdf_url      = EXCLUDED.pdf_url;

  RETURN jsonb_build_object('ok', true);
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('ok', false, 'message', sqlerrm);
END;
$function$;

CREATE OR REPLACE FUNCTION public.etat_jeton_widget()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM public._exiger_admin_rh();
  RETURN (SELECT jsonb_build_object('actif', true, 'cree_le', j.cree_le, 'dernier_usage', j.dernier_usage)
          FROM public.widget_jetons j JOIN public.employes e ON e.id = j.employe_id
          WHERE e.auth_user_id = auth.uid() AND j.revoque_le IS NULL
          ORDER BY j.cree_le DESC LIMIT 1);
END $function$;

CREATE OR REPLACE FUNCTION public.etat_pin_kiosque()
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
  PERFORM _exiger_admin_rh();
  FOR r IN SELECT DISTINCT auth_user_id FROM pin_essais WHERE at >= now() - interval '1 day' LOOP
    SELECT * INTO b FROM _pin_blocage(r.auth_user_id);
    IF b.echecs_jour > 0 OR b.bloque_jusqua IS NOT NULL THEN
      v_res := v_res || jsonb_build_object(
        'compte', CASE WHEN EXISTS (SELECT 1 FROM comptes_kiosque WHERE auth_user_id = r.auth_user_id)
                       THEN 'Kiosque' ELSE coalesce((SELECT prenom || ' ' || nom FROM employes WHERE auth_user_id = r.auth_user_id LIMIT 1), 'Autre compte') END,
        'echecs_jour', b.echecs_jour,
        'bloque_jusqua', b.bloque_jusqua,
        'raison', b.raison);
    END IF;
  END LOOP;
  RETURN v_res;
END;
$function$;

CREATE OR REPLACE FUNCTION public.expedition_annuler(p_id bigint, p_numero text, p_motif text, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_row expeditions_loxam;
BEGIN
  IF btrim(coalesce(p_motif, '')) = '' THEN RETURN jsonb_build_object('ok', false, 'message', 'Motif obligatoire'); END IF;
  UPDATE expeditions_loxam
     SET statut = 'annulee', motif_annulation = btrim(p_motif), annule_par = nullif(btrim(p_par), ''), annule_le = now()
   WHERE statut <> 'annulee'
     AND ((p_id IS NOT NULL AND id = p_id) OR (p_id IS NULL AND numero = btrim(coalesce(p_numero, ''))))
  RETURNING * INTO v_row;
  IF v_row.id IS NULL THEN RETURN jsonb_build_object('ok', false, 'message', 'Commande introuvable ou déjà annulée'); END IF;
  RETURN jsonb_build_object('ok', true, 'expedition', to_jsonb(v_row));
END;
$function$;

CREATE OR REPLACE FUNCTION public.expedition_enregistrer(p jsonb, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_num  text := btrim(coalesce(p->>'numero', ''));
  v_mods jsonb := public._expedition_modules(p->'modules');
  v_row  expeditions_loxam;
BEGIN
  IF v_num = '' OR v_num !~ '^[0-9A-Za-z-]{4,20}$' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'N° de commande invalide : « ' || v_num || ' »');
  END IF;
  IF jsonb_array_length(v_mods) = 0 THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Aucun module');
  END IF;
  IF EXISTS (SELECT 1 FROM expeditions_loxam WHERE numero = v_num AND statut <> 'annulee') THEN
    RETURN jsonb_build_object('ok', false, 'deja', true, 'message', 'Commande n° ' || v_num || ' déjà enregistrée');
  END IF;
  INSERT INTO expeditions_loxam (numero, date_commande, agence, destination, adresse, a_partir_du, bt, modules, source, pdf, saisi_par)
  VALUES (v_num,
          nullif(p->>'date_commande', '')::date,
          nullif(btrim(p->>'agence'), ''),
          nullif(btrim(p->>'destination'), ''),
          nullif(btrim(p->>'adresse'), ''),
          nullif(p->>'a_partir_du', '')::date,
          nullif(btrim(p->>'bt'), ''),
          v_mods,
          CASE WHEN p->>'source' IN ('texte', 'ocr', 'manuel') THEN p->>'source' ELSE 'ocr' END,
          CASE WHEN jsonb_typeof(p->'pdf') = 'object' THEN p->'pdf' END,
          nullif(btrim(p_par), ''))
  RETURNING * INTO v_row;
  RETURN jsonb_build_object('ok', true, 'expedition', to_jsonb(v_row));
END;
$function$;

CREATE OR REPLACE FUNCTION public.expedition_modifier(p_id bigint, p jsonb, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_avant expeditions_loxam;
  v_row   expeditions_loxam;
  v_mods  jsonb := public._expedition_modules(p->'modules');
BEGIN
  SELECT * INTO v_avant FROM expeditions_loxam WHERE id = p_id AND statut <> 'annulee' FOR UPDATE;
  IF v_avant.id IS NULL THEN RETURN jsonb_build_object('ok', false, 'message', 'Commande introuvable ou annulée'); END IF;
  IF jsonb_array_length(v_mods) = 0 THEN RETURN jsonb_build_object('ok', false, 'message', 'Aucun module'); END IF;
  UPDATE expeditions_loxam
     SET agence = nullif(btrim(p->>'agence'), ''),
         destination = nullif(btrim(p->>'destination'), ''),
         adresse = nullif(btrim(p->>'adresse'), ''),
         a_partir_du = nullif(p->>'a_partir_du', '')::date,
         date_commande = coalesce(nullif(p->>'date_commande', '')::date, date_commande),
         bt = nullif(btrim(p->>'bt'), ''),
         modules = v_mods,
         pdf = CASE WHEN jsonb_typeof(p->'pdf') = 'object' AND p->'pdf' ? 'id' THEN p->'pdf' ELSE pdf END,
         source = CASE WHEN jsonb_typeof(p->'pdf') = 'object' AND nullif(btrim(p->>'source'), '') IS NOT NULL THEN btrim(p->>'source') ELSE source END,
         modifie_par = nullif(btrim(p_par), ''), modifie_le = now()
   WHERE id = p_id
  RETURNING * INTO v_row;
  RETURN jsonb_build_object('ok', true, 'avant', to_jsonb(v_avant), 'expedition', to_jsonb(v_row));
END;
$function$;

CREATE OR REPLACE FUNCTION public.expeditions_actives(p_numeros text[])
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce(jsonb_agg(DISTINCT e.numero), '[]'::jsonb)
    FROM expeditions_loxam e
   WHERE e.statut <> 'annulee' AND e.numero = ANY (coalesce(p_numeros, '{}'::text[]));
$function$;

CREATE OR REPLACE FUNCTION public.expeditions_liste()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce(jsonb_agg(to_jsonb(e) ORDER BY e.id DESC), '[]'::jsonb)
    FROM expeditions_loxam e
   WHERE e.statut <> 'annulee'
      OR e.id IN (SELECT id FROM expeditions_loxam ORDER BY id DESC LIMIT 200);
$function$;

CREATE OR REPLACE FUNCTION public.expeditions_verifier(p_numeros text[])
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'numero', n.numero,
           'deja', (SELECT jsonb_build_object('id', e.id, 'le', e.cree_le, 'par', e.saisi_par)
                      FROM expeditions_loxam e WHERE e.numero = n.numero AND e.statut <> 'annulee' LIMIT 1)
         ) ORDER BY n.ord), '[]'::jsonb)
    FROM unnest(coalesce(p_numeros, '{}'::text[])) WITH ORDINALITY AS n(numero, ord);
$function$;

CREATE OR REPLACE FUNCTION public.facturation_importer_ebp(p_lignes jsonb, p_fichier text, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  l jsonb;
  v_code text; v_num text; v_date date; v_ht numeric;
  v_lues int := 0; v_nouv int := 0; v_sans int := 0; n int;
BEGIN
  IF jsonb_typeof(p_lignes) <> 'array' THEN RETURN jsonb_build_object('ok', false, 'message', 'Lignes manquantes'); END IF;
  FOR l IN SELECT * FROM jsonb_array_elements(p_lignes) LOOP
    v_num := btrim(coalesce(l->>'numero', ''));
    CONTINUE WHEN v_num = '';
    v_lues := v_lues + 1;
    v_code := nullif(upper(btrim(coalesce(l->>'code', ''))), '');
    BEGIN v_date := nullif(btrim(coalesce(l->>'date', '')), '')::date; EXCEPTION WHEN others THEN v_date := NULL; END;
    BEGIN v_ht := nullif(btrim(coalesce(l->>'ht', '')), '')::numeric; EXCEPTION WHEN others THEN v_ht := NULL; END;
    INSERT INTO factures_ebp (numero, date_facture, total_ht, code_module, code_interne, commande, affaire, code_planning, importe_par)
    VALUES (v_num, v_date, v_ht, btrim(coalesce(l->>'module', '')), nullif(btrim(coalesce(l->>'interne', '')), ''),
            nullif(btrim(coalesce(l->>'commande', '')), ''), nullif(btrim(coalesce(l->>'affaire', '')), ''), v_code, p_par)
    ON CONFLICT (numero, code_module) DO UPDATE
      SET date_facture = EXCLUDED.date_facture, total_ht = EXCLUDED.total_ht, code_interne = EXCLUDED.code_interne,
          commande = EXCLUDED.commande, affaire = EXCLUDED.affaire,
          code_planning = coalesce(EXCLUDED.code_planning, factures_ebp.code_planning);
    IF v_code IS NULL THEN
      IF NOT EXISTS (SELECT 1 FROM factures_ebp WHERE numero = v_num AND code_module = btrim(coalesce(l->>'module', '')) AND code_planning IS NOT NULL)
      THEN v_sans := v_sans + 1; END IF;
      CONTINUE;
    END IF;
    INSERT INTO facturation_modules AS m (code_planning, statut, facture_numero, facture_date, facture_ht, commande, source, maj_par)
    VALUES (v_code, 'facture', v_num, v_date, v_ht, nullif(btrim(coalesce(l->>'commande', '')), ''), 'ebp', p_par)
    ON CONFLICT (code_planning) DO UPDATE
      SET statut = 'facture', facture_numero = EXCLUDED.facture_numero, facture_date = EXCLUDED.facture_date,
          facture_ht = EXCLUDED.facture_ht, commande = EXCLUDED.commande, motif = NULL, source = 'ebp',
          maj_par = EXCLUDED.maj_par, maj_le = now()
      WHERE m.source <> 'ebp' OR m.statut <> 'facture';
    GET DIAGNOSTICS n = ROW_COUNT;
    v_nouv := v_nouv + n;
  END LOOP;
  INSERT INTO facturation_imports (genre, fichier, nb_lues, nb_nouveaux, nb_sans_module, par)
  VALUES ('ebp', p_fichier, v_lues, v_nouv, v_sans, p_par);
  RETURN jsonb_build_object('ok', true, 'lues', v_lues, 'nouveaux', v_nouv, 'sans_module', v_sans);
END;
$function$;

CREATE OR REPLACE FUNCTION public.facturation_importer_matrice(p_lignes jsonb, p_fichier text, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_lues int; v_nouv int;
BEGIN
  IF jsonb_typeof(p_lignes) <> 'array' THEN RETURN jsonb_build_object('ok', false, 'message', 'Lignes manquantes'); END IF;
  SELECT count(*) INTO v_lues FROM jsonb_array_elements(p_lignes) l WHERE btrim(coalesce(l->>'code', '')) <> '';
  WITH src AS (
    SELECT DISTINCT ON (upper(btrim(l->>'code'))) upper(btrim(l->>'code')) AS code,
           nullif(btrim(coalesce(l->>'numero', '')), '') AS numero,
           CASE WHEN btrim(coalesce(l->>'ht', '')) ~ '^-?\d+(\.\d+)?$' THEN (l->>'ht')::numeric END AS ht
      FROM jsonb_array_elements(p_lignes) l
     WHERE btrim(coalesce(l->>'code', '')) <> ''
     ORDER BY upper(btrim(l->>'code')), (nullif(btrim(coalesce(l->>'numero', '')), '') IS NULL)
  ), ins AS (
    INSERT INTO facturation_modules (code_planning, statut, facture_numero, facture_ht, source, maj_par)
    SELECT code, 'facture', numero, ht, 'matrice', p_par FROM src
    ON CONFLICT (code_planning) DO NOTHING
    RETURNING 1
  )
  SELECT count(*) INTO v_nouv FROM ins;
  INSERT INTO facturation_imports (genre, fichier, nb_lues, nb_nouveaux, par) VALUES ('matrice', p_fichier, v_lues, v_nouv, p_par);
  RETURN jsonb_build_object('ok', true, 'lues', v_lues, 'nouveaux', v_nouv);
END;
$function$;

CREATE OR REPLACE FUNCTION public.facturation_liste()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT jsonb_build_object(
    'modules', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'code', m.code_planning, 'statut', m.statut, 'numero', m.facture_numero, 'date', m.facture_date,
        'ht', m.facture_ht, 'commande', m.commande, 'motif', m.motif, 'source', m.source,
        'par', m.maj_par, 'le', m.maj_le)) FROM facturation_modules m), '[]'::jsonb),
    'sans_module', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'numero', f.numero, 'date', f.date_facture, 'ht', f.total_ht, 'module', f.code_module,
        'commande', f.commande, 'affaire', f.affaire) ORDER BY f.date_facture DESC, f.numero DESC)
        FROM factures_ebp f WHERE f.code_planning IS NULL), '[]'::jsonb),
    'imports', coalesce((SELECT jsonb_agg(to_jsonb(i) ORDER BY i.le DESC) FROM (
        SELECT DISTINCT ON (genre) genre, fichier, nb_lues, nb_nouveaux, nb_sans_module, par, le
          FROM facturation_imports ORDER BY genre, le DESC) i), '[]'::jsonb)
  );
$function$;

CREATE OR REPLACE FUNCTION public.facturation_maj(p_code text, p jsonb, p_par text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_code text := upper(btrim(coalesce(p_code, '')));
  v_statut text := btrim(coalesce(p->>'statut', ''));
  v_num text := nullif(btrim(coalesce(p->>'numero', '')), '');
  v_motif text := nullif(btrim(coalesce(p->>'motif', '')), '');
  v_date date; v_ht numeric;
  v_row facturation_modules;
BEGIN
  IF v_code = '' THEN RETURN jsonb_build_object('ok', false, 'message', 'Code manquant'); END IF;
  IF v_statut = 'auto' THEN
    DELETE FROM facturation_modules WHERE code_planning = v_code;
    RETURN jsonb_build_object('ok', true, 'module', NULL);
  END IF;
  IF v_statut NOT IN ('facture', 'non_facture', 'a_facturer') THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Statut inconnu : ' || v_statut);
  END IF;
  IF v_statut = 'facture' AND v_num IS NULL THEN RETURN jsonb_build_object('ok', false, 'message', 'N° de facture manquant'); END IF;
  IF v_statut = 'non_facture' AND v_motif IS NULL THEN RETURN jsonb_build_object('ok', false, 'message', 'Motif manquant'); END IF;
  BEGIN
    v_date := nullif(btrim(coalesce(p->>'date', '')), '')::date;
    v_ht := nullif(btrim(coalesce(p->>'ht', '')), '')::numeric;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Date ou montant illisible');
  END;
  INSERT INTO facturation_modules (code_planning, statut, facture_numero, facture_date, facture_ht, motif, source, maj_par)
  VALUES (v_code, v_statut,
          CASE WHEN v_statut = 'facture' THEN v_num END, CASE WHEN v_statut = 'facture' THEN v_date END,
          CASE WHEN v_statut = 'facture' THEN v_ht END, CASE WHEN v_statut = 'non_facture' THEN v_motif END,
          'saisie', nullif(btrim(coalesce(p_par, '')), ''))
  ON CONFLICT (code_planning) DO UPDATE
    SET statut = EXCLUDED.statut, facture_numero = EXCLUDED.facture_numero, facture_date = EXCLUDED.facture_date,
        facture_ht = EXCLUDED.facture_ht, commande = NULL, motif = EXCLUDED.motif, source = 'saisie',
        maj_par = EXCLUDED.maj_par, maj_le = now()
  RETURNING * INTO v_row;
  RETURN jsonb_build_object('ok', true, 'module', jsonb_build_object(
    'code', v_row.code_planning, 'statut', v_row.statut, 'numero', v_row.facture_numero, 'date', v_row.facture_date,
    'ht', v_row.facture_ht, 'commande', v_row.commande, 'motif', v_row.motif, 'source', v_row.source,
    'par', v_row.maj_par, 'le', v_row.maj_le));
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_acces_externes_rh()
 RETURNS TABLE(id uuid, nom text, prenom text, date_sortie date, contrat_en_cours boolean, compte_pwa text, compte_actif boolean, is_rh_admin boolean, accorde_le timestamp with time zone, accorde_par text, motif text)
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
  SELECT public._exiger_admin_rh();
  SELECT e.id, e.nom, e.prenom, e.date_sortie, public._employe_present(e),
         c.role, c.actif, e.is_rh_admin,
         j.at, j.auteur, j.motif
  FROM employes e
  LEFT JOIN LATERAL (
    SELECT c.role, c.actif FROM comptes_pwa c
    WHERE c.employe_id = e.id
    ORDER BY c.actif DESC LIMIT 1
  ) c ON true
  LEFT JOIN LATERAL (
    SELECT j.at, j.auteur, j.motif FROM rh_journal j
    WHERE j.employe_id = e.id AND j.action LIKE 'Accès externe accordé%'
    ORDER BY j.id DESC LIMIT 1
  ) j ON true
  WHERE e.acces_externe AND NOT e.supprime
  ORDER BY e.nom, e.prenom;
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

CREATE OR REPLACE FUNCTION public.get_conges_rh()
 RETURNS SETOF conges
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
  SELECT public._exiger_suivi_rh();
  SELECT * FROM conges ORDER BY date_debut DESC;
$function$;

CREATE OR REPLACE FUNCTION public.get_contrats_rh(p_employe_id uuid)
 RETURNS TABLE(id uuid, date_debut date, date_fin date, type_contrat text, classe_num smallint, taux_horaire numeric, heures_semaine numeric, heures_sup_semaine numeric, poste text, forfait_jour boolean, forfait_jours_an smallint)
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
  SELECT public._exiger_admin_rh();
  SELECT id, date_debut, date_fin, type_contrat, classe_num, taux_horaire, heures_semaine, heures_sup_semaine, poste, forfait_jour, forfait_jours_an
  FROM contrats
  WHERE employe_id = p_employe_id
  ORDER BY date_debut DESC, created_at DESC;
$function$;

CREATE OR REPLACE FUNCTION public.get_employes_annuaire()
 RETURNS TABLE(id uuid, nom text, prenom text, poste text, a_fiche_rh boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT e.id, e.nom, e.prenom, CASE WHEN e.acces_externe AND NOT public._employe_present(e) THEN 'Personne externe' ELSE e.poste END,
         e.classe_num IS NOT NULL
  FROM employes e
  WHERE public._acces_applis(e)
  ORDER BY e.nom, e.prenom;
$function$;

CREATE OR REPLACE FUNCTION public.get_employes_rh()
 RETURNS TABLE(id uuid, nom text, prenom text, classe_num smallint, taux_horaire numeric, heures_semaine numeric, heures_sup_semaine numeric, date_entree date, date_sortie date, type_contrat text, poste text, notes text, has_badge boolean, adresse text, telephone_perso text, email_perso text, alerte_vue boolean, portail_actif boolean, hausse_date date, hausse_taux numeric, acces_externe boolean)
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
  SELECT public._exiger_admin_rh();
  SELECT public._appliquer_remunerations();
  SELECT e.id, e.nom, e.prenom, e.classe_num, e.taux_horaire, e.heures_semaine, e.heures_sup_semaine,
         e.date_entree, e.date_sortie, e.type_contrat, e.poste, e.notes,
         e.nfc_uid IS NOT NULL,
         e.adresse, e.telephone_perso, e.email_perso,
         COALESCE(c.alerte_vue, false),
         e.auth_user_id IS NOT NULL,
         h.date_effet, h.taux_horaire,
         e.acces_externe
  FROM employes e
  LEFT JOIN LATERAL (
    SELECT c.id, c.date_debut, c.alerte_vue FROM contrats c
    WHERE c.employe_id = e.id
    ORDER BY c.date_debut DESC, c.created_at DESC LIMIT 1
  ) c ON true
  LEFT JOIN LATERAL (
    SELECT r.date_effet, r.taux_horaire FROM remunerations r
    WHERE r.contrat_id = c.id
      AND r.date_effet > GREATEST((now() AT TIME ZONE 'Europe/Paris')::date, c.date_debut)
    ORDER BY r.date_effet, r.created_at LIMIT 1
  ) h ON true
  WHERE e.supprime = false
  ORDER BY e.nom, e.prenom;
$function$;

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

CREATE OR REPLACE FUNCTION public.get_employes_supprimes_rh()
 RETURNS TABLE(id uuid, nom text, prenom text, date_entree date, date_sortie date, type_contrat text, poste text, updated_at timestamp with time zone)
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
  SELECT public._exiger_admin_rh();
  SELECT id, nom, prenom, date_entree, date_sortie, type_contrat, poste, updated_at
  FROM employes
  WHERE supprime = true
  ORDER BY updated_at DESC;
$function$;

CREATE OR REPLACE FUNCTION public.get_mes_conges_rh()
 RETURNS SETOF conges
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
  SELECT c.* FROM conges c
  JOIN employes e ON e.id = c.employe_id
  WHERE e.auth_user_id = auth.uid() AND e.supprime = false
  ORDER BY c.date_debut DESC;
$function$;

CREATE OR REPLACE FUNCTION public.get_mes_heures_rh(p_debut date, p_fin date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE
  v_employe_id uuid;
BEGIN
  SELECT id INTO v_employe_id FROM employes WHERE auth_user_id = auth.uid() AND supprime = false;
  IF v_employe_id IS NULL THEN
    RETURN jsonb_build_object('ok', false);
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'heures', COALESCE((SELECT jsonb_agg(h) FROM heures_rapport_vue h
                         WHERE h.employe_id = v_employe_id AND h.date BETWEEN p_debut AND p_fin), '[]'::jsonb),
    'badges', COALESCE((SELECT jsonb_agg(p) FROM pointages_rapport_vue p
                         WHERE p.employe_id = v_employe_id AND p.date BETWEEN p_debut AND p_fin), '[]'::jsonb),
    'corrections', COALESCE((SELECT jsonb_agg(c) FROM heures_corrections c
                              WHERE c.employe_id = v_employe_id AND c.date BETWEEN p_debut AND p_fin), '[]'::jsonb)
  );
END;
$function$;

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

CREATE OR REPLACE FUNCTION public.get_pointages_periode_rh(p_debut date, p_fin date)
 RETURNS TABLE(id uuid, employe_id uuid, type text, horodatage timestamp with time zone, date date, source text, valide boolean, raison_modif text, modifie_par text, horodatage_origine timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM public._exiger_suivi_rh();
  RETURN QUERY
    SELECT p.id, p.employe_id, p.type, p.horodatage, (p.horodatage AT TIME ZONE 'Europe/Paris')::date,
           p.source, p.valide, p.raison_modif, p.modifie_par, p.horodatage_origine
    FROM public.pointages p
    WHERE (p.horodatage AT TIME ZONE 'Europe/Paris')::date BETWEEN p_debut AND p_fin
    ORDER BY p.horodatage;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_remunerations_rh(p_employe_id uuid)
 RETURNS TABLE(id uuid, contrat_id uuid, contrat_debut date, contrat_fin date, type_contrat text, date_effet date, classe_num smallint, taux_horaire numeric, heures_semaine numeric, heures_sup_semaine numeric, poste text, motif text, note text, saisi_par text, created_at timestamp with time zone, a_venir boolean)
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT public._exiger_admin_rh();
  SELECT r.id, c.id, c.date_debut, c.date_fin, c.type_contrat,
         r.date_effet, r.classe_num, r.taux_horaire, r.heures_semaine, r.heures_sup_semaine,
         r.poste, r.motif, r.note, r.saisi_par, r.created_at,
         r.date_effet > GREATEST((now() AT TIME ZONE 'Europe/Paris')::date, c.date_debut)
  FROM remunerations r
  JOIN contrats c ON c.id = r.contrat_id
  WHERE r.employe_id = p_employe_id
  ORDER BY c.date_debut DESC, c.created_at DESC, r.date_effet DESC, r.created_at DESC;
$function$;
