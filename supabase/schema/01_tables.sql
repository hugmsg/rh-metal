CREATE TABLE public.arrivees (
  cle text NOT NULL,
  rang integer NOT NULL,
  ligne integer,
  code text NOT NULL,
  type text,
  num_module text,
  plaques text,
  num_serie text,
  chauffeur text,
  lv text,
  date_arrivee date,
  agence text,
  bt text,
  pastille text,
  destination text,
  commentaire text,
  longueur_ml numeric,
  parti boolean DEFAULT false NOT NULL,
  saisi_par text,
  lien_reception text,
  brut jsonb NOT NULL,
  empreinte text NOT NULL,
  cree_le timestamp with time zone DEFAULT now() NOT NULL,
  maj_le timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT arrivees_pkey PRIMARY KEY (cle)
);
ALTER TABLE public.arrivees ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.badges_inconnus (
  uid text NOT NULL,
  vu_le timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT badges_inconnus_pkey PRIMARY KEY (uid)
);
ALTER TABLE public.badges_inconnus ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.chiffrage_a_faire (
  code_planning text NOT NULL,
  modele text DEFAULT 'etabli'::text NOT NULL,
  origine text DEFAULT 'production'::text NOT NULL,
  par text,
  le timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT chiffrage_a_faire_code_planning_check CHECK (((code_planning = upper(code_planning)) AND (code_planning <> ''::text))),
  CONSTRAINT chiffrage_a_faire_modele_check CHECK ((modele = ANY (ARRAY['etabli'::text, 'module'::text, 'container'::text]))),
  CONSTRAINT chiffrage_a_faire_origine_check CHECK ((origine = ANY (ARRAY['arrivee'::text, 'production'::text]))),
  CONSTRAINT chiffrage_a_faire_pkey PRIMARY KEY (code_planning)
);
ALTER TABLE public.chiffrage_a_faire ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.chiffrages (
  id bigint DEFAULT nextval('chiffrages_id_seq'::regclass) NOT NULL,
  numero text NOT NULL,
  indice text DEFAULT ''::text NOT NULL,
  code_planning text NOT NULL,
  numero_parc text,
  type_materiel text,
  modele text DEFAULT 'etabli'::text NOT NULL,
  agence text,
  remarque text,
  lignes jsonb DEFAULT '[]'::jsonb NOT NULL,
  total_mo numeric(12,2) DEFAULT 0 NOT NULL,
  total_pieces numeric(12,2) DEFAULT 0 NOT NULL,
  total_ht numeric(12,2) DEFAULT 0 NOT NULL,
  taux_tva numeric(5,2) DEFAULT 20 NOT NULL,
  total_tva numeric(12,2) DEFAULT 0 NOT NULL,
  total_ttc numeric(12,2) DEFAULT 0 NOT NULL,
  statut text DEFAULT 'brouillon'::text NOT NULL,
  pdf jsonb,
  cree_par text,
  cree_le timestamp with time zone DEFAULT now() NOT NULL,
  modifie_par text,
  modifie_le timestamp with time zone DEFAULT now() NOT NULL,
  envoye_par text,
  envoye_le timestamp with time zone,
  statut_par text,
  statut_le timestamp with time zone,
  motif text,
  commande_ref text,
  CONSTRAINT chiffrages_modele_check CHECK ((modele = ANY (ARRAY['etabli'::text, 'module'::text, 'container'::text]))),
  CONSTRAINT chiffrages_pkey PRIMARY KEY (id),
  CONSTRAINT chiffrages_statut_check CHECK ((statut = ANY (ARRAY['brouillon'::text, 'envoye'::text, 'commande'::text, 'refuse'::text, 'annule'::text])))
);
ALTER TABLE public.chiffrages ENABLE ROW LEVEL SECURITY;
CREATE TABLE public.commandes_loxam (
  id bigint DEFAULT nextval('commandes_loxam_id_seq'::regclass) NOT NULL,
  numero text NOT NULL,
  date_commande date,
  quantite numeric(10,2),
  libelle text,
  total_ht numeric(12,2),
  affaire text,
  ref_module text,
  destination text,
  client text,
  adresse text,
  date_souhaitee date,
  code_planning text,
  ot_numero text,
  ot_total numeric(12,2),
  verif_prix text,
  source text DEFAULT 'texte'::text NOT NULL,
  pdf jsonb,
  statut text DEFAULT 'validee'::text NOT NULL,
  motif_annulation text,
  saisi_par text,
  cree_le timestamp with time zone DEFAULT now() NOT NULL,
  annule_par text,
  annule_le timestamp with time zone,
  ebp_le timestamp with time zone,
  ebp_par text,
  modifie_par text,
  modifie_le timestamp with time zone,
  CONSTRAINT commandes_loxam_pkey PRIMARY KEY (id),
  CONSTRAINT commandes_loxam_source_check CHECK ((source = ANY (ARRAY['texte'::text, 'ocr'::text, 'manuel'::text]))),
  CONSTRAINT commandes_loxam_statut_check CHECK ((statut = ANY (ARRAY['validee'::text, 'annulee'::text])))
);
ALTER TABLE public.commandes_loxam ENABLE ROW LEVEL SECURITY;
CREATE TABLE public.comptes_kiosque (
  auth_user_id uuid NOT NULL,
  libelle text NOT NULL,
  cree_le timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT comptes_kiosque_pkey PRIMARY KEY (auth_user_id)
);
ALTER TABLE public.comptes_kiosque ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.comptes_pwa (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  employe_id uuid NOT NULL,
  role text DEFAULT 'utilisateur'::text NOT NULL,
  activites text[] DEFAULT ARRAY['loxam'::text] NOT NULL,
  actif boolean DEFAULT true NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  updated_at timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT comptes_pwa_employe_id_key UNIQUE (employe_id),
  CONSTRAINT comptes_pwa_pkey PRIMARY KEY (id),
  CONSTRAINT comptes_pwa_role_check CHECK ((role = ANY (ARRAY['admin'::text, 'utilisateur'::text])))
);
ALTER TABLE public.comptes_pwa ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.config_interne (
  cle text NOT NULL,
  valeur text NOT NULL,
  CONSTRAINT config_interne_pkey PRIMARY KEY (cle)
);
ALTER TABLE public.config_interne ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.conges (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  employe_id uuid NOT NULL,
  type text NOT NULL,
  date_debut date NOT NULL,
  date_fin date NOT NULL,
  jours numeric NOT NULL,
  motif text,
  notes text,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  updated_at timestamp with time zone DEFAULT now() NOT NULL,
  demi_journee text,
  CONSTRAINT conges_pkey PRIMARY KEY (id),
  CONSTRAINT conges_dates_check CHECK ((date_fin >= date_debut)),
  CONSTRAINT conges_demi_journee_check CHECK ((demi_journee = ANY (ARRAY['am'::text, 'pm'::text]))),
  CONSTRAINT conges_type_check CHECK ((type = ANY (ARRAY['cp'::text, 'maladie'::text, 'evenement_familial'::text, 'sans_solde'::text, 'autre'::text])))
);
ALTER TABLE public.conges ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.connexion_pwa_essais (
  id bigint DEFAULT nextval('connexion_pwa_essais_id_seq'::regclass) NOT NULL,
  at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
  compte_id uuid NOT NULL,
  resultat text NOT NULL,
  CONSTRAINT connexion_pwa_essais_pkey PRIMARY KEY (id),
  CONSTRAINT connexion_pwa_essais_resultat_check CHECK ((resultat = ANY (ARRAY['echec'::text, 'ok'::text, 'deblocage'::text])))
);
ALTER TABLE public.connexion_pwa_essais ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.contrats (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  employe_id uuid NOT NULL,
  date_debut date NOT NULL,
  date_fin date,
  type_contrat text DEFAULT 'CDI'::text NOT NULL,
  classe_num smallint DEFAULT 1 NOT NULL,
  taux_horaire numeric DEFAULT 0 NOT NULL,
  heures_semaine numeric DEFAULT 35 NOT NULL,
  heures_sup_semaine numeric DEFAULT 0 NOT NULL,
  poste text,
  forfait_jour boolean DEFAULT false NOT NULL,
  forfait_jours_an smallint,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  alerte_vue boolean DEFAULT false NOT NULL,
  CONSTRAINT contrats_pkey PRIMARY KEY (id)
);
ALTER TABLE public.contrats ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.cp_ajustements (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  employe_id uuid NOT NULL,
  jours numeric NOT NULL,
  raison text NOT NULL,
  motif text NOT NULL,
  cree_par text,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT cp_ajustements_pkey PRIMARY KEY (id),
  CONSTRAINT cp_ajustements_jours_check CHECK ((jours <> (0)::numeric)),
  CONSTRAINT cp_ajustements_raison_check CHECK ((raison = ANY (ARRAY['report'::text, 'correction'::text])))
);
ALTER TABLE public.cp_ajustements ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.employes (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  nom text NOT NULL,
  prenom text NOT NULL,
  pin_hash text,
  nfc_uid text,
  actif boolean DEFAULT true NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  updated_at timestamp with time zone DEFAULT now() NOT NULL,
  classe_num smallint,
  taux_horaire numeric(10,2),
  heures_semaine numeric(5,2) DEFAULT 35 NOT NULL,
  heures_sup_semaine numeric(5,2) DEFAULT 0 NOT NULL,
  date_entree date,
  date_sortie date,
  type_contrat text,
  poste text,
  notes text,
  supprime boolean DEFAULT false NOT NULL,
  adresse text,
  telephone_perso text,
  email_perso text,
  auth_user_id uuid,
  is_rh_admin boolean DEFAULT false NOT NULL,
  acces_externe boolean DEFAULT false NOT NULL,
  is_rh_lecteur boolean DEFAULT false NOT NULL,
  auth_user_id_suivi uuid,
  email_pro text,
  CONSTRAINT employes_auth_user_id_key UNIQUE (auth_user_id),
  CONSTRAINT employes_auth_user_id_suivi_key UNIQUE (auth_user_id_suivi),
  CONSTRAINT employes_nfc_uid_key UNIQUE (nfc_uid),
  CONSTRAINT employes_pkey PRIMARY KEY (id),
  CONSTRAINT employes_classe_num_check CHECK (((classe_num >= 1) AND (classe_num <= 18)))
);
ALTER TABLE public.employes ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.expeditions_loxam (
  id bigint DEFAULT nextval('expeditions_loxam_id_seq'::regclass) NOT NULL,
  numero text NOT NULL,
  date_commande date,
  agence text,
  destination text,
  adresse text,
  a_partir_du date,
  bt text,
  modules jsonb DEFAULT '[]'::jsonb NOT NULL,
  source text DEFAULT 'ocr'::text NOT NULL,
  pdf jsonb,
  statut text DEFAULT 'validee'::text NOT NULL,
  motif_annulation text,
  saisi_par text,
  cree_le timestamp with time zone DEFAULT now() NOT NULL,
  modifie_par text,
  modifie_le timestamp with time zone,
  annule_par text,
  annule_le timestamp with time zone,
  CONSTRAINT expeditions_loxam_pkey PRIMARY KEY (id),
  CONSTRAINT expeditions_loxam_source_check CHECK ((source = ANY (ARRAY['texte'::text, 'ocr'::text, 'manuel'::text]))),
  CONSTRAINT expeditions_loxam_statut_check CHECK ((statut = ANY (ARRAY['validee'::text, 'annulee'::text])))
);
ALTER TABLE public.expeditions_loxam ENABLE ROW LEVEL SECURITY;
CREATE TABLE public.facturation_imports (
  id bigint DEFAULT nextval('facturation_imports_id_seq'::regclass) NOT NULL,
  genre text NOT NULL,
  fichier text,
  nb_lues integer DEFAULT 0 NOT NULL,
  nb_nouveaux integer DEFAULT 0 NOT NULL,
  nb_sans_module integer DEFAULT 0 NOT NULL,
  par text,
  le timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT facturation_imports_pkey PRIMARY KEY (id),
  CONSTRAINT facturation_imports_genre_check CHECK ((genre = ANY (ARRAY['ebp'::text, 'matrice'::text])))
);
ALTER TABLE public.facturation_imports ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.facturation_modules (
  code_planning text NOT NULL,
  statut text NOT NULL,
  facture_numero text,
  facture_date date,
  facture_ht numeric(12,2),
  commande text,
  motif text,
  source text NOT NULL,
  maj_par text,
  maj_le timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT facturation_modules_pkey PRIMARY KEY (code_planning),
  CONSTRAINT facturation_modules_code_planning_check CHECK (((code_planning = upper(btrim(code_planning))) AND (code_planning <> ''::text))),
  CONSTRAINT facturation_modules_source_check CHECK ((source = ANY (ARRAY['ebp'::text, 'matrice'::text, 'saisie'::text]))),
  CONSTRAINT facturation_modules_statut_check CHECK ((statut = ANY (ARRAY['facture'::text, 'non_facture'::text, 'a_facturer'::text])))
);
ALTER TABLE public.facturation_modules ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.factures_ebp (
  id bigint DEFAULT nextval('factures_ebp_id_seq'::regclass) NOT NULL,
  numero text NOT NULL,
  date_facture date,
  total_ht numeric(12,2),
  code_module text DEFAULT ''::text NOT NULL,
  code_interne text,
  commande text,
  affaire text,
  code_planning text,
  importe_le timestamp with time zone DEFAULT now() NOT NULL,
  importe_par text,
  CONSTRAINT factures_ebp_pkey PRIMARY KEY (id),
  CONSTRAINT factures_ebp_numero_code_module_key UNIQUE (numero, code_module)
);
ALTER TABLE public.factures_ebp ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.heures_corrections (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  employe_id uuid NOT NULL,
  date date NOT NULL,
  delta_min integer NOT NULL,
  commentaire text NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT heures_corrections_pkey PRIMARY KEY (id)
);
ALTER TABLE public.heures_corrections ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.heures_journalieres (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  employe_id uuid NOT NULL,
  date date NOT NULL,
  heure_entree timestamp with time zone,
  heure_sortie timestamp with time zone,
  duree_brute interval,
  duree_pause interval DEFAULT '00:00:00'::interval NOT NULL,
  duree_nette interval,
  statut text DEFAULT 'ABSENT'::text NOT NULL,
  pause_legale_appliquee boolean DEFAULT false NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  updated_at timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT heures_journalieres_employe_id_date_key UNIQUE (employe_id, date),
  CONSTRAINT heures_journalieres_pkey PRIMARY KEY (id),
  CONSTRAINT heures_journalieres_statut_check CHECK ((statut = ANY (ARRAY['EN_SERVICE'::text, 'EN_PAUSE'::text, 'SORTI'::text, 'ANOMALIE'::text, 'ABSENT'::text])))
);
ALTER TABLE public.heures_journalieres ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.jours_feries (
  date date NOT NULL,
  libelle text NOT NULL,
  CONSTRAINT jours_feries_pkey PRIMARY KEY (date)
);
ALTER TABLE public.jours_feries ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.jours_feries_annees (
  annee integer NOT NULL,
  genere_le timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT jours_feries_annees_pkey PRIMARY KEY (annee)
);
ALTER TABLE public.jours_feries_annees ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.jours_statut (
  employe_id uuid NOT NULL,
  date date NOT NULL,
  statut text NOT NULL,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT jours_statut_pkey PRIMARY KEY (employe_id, date),
  CONSTRAINT jours_statut_statut_check CHECK ((statut = ANY (ARRAY['ferie'::text, 'non_travaille'::text])))
);
ALTER TABLE public.jours_statut ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.kiosque_etat (
  id smallint DEFAULT 1 NOT NULL,
  vu_le timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT kiosque_etat_id_check CHECK ((id = 1)),
  CONSTRAINT kiosque_etat_pkey PRIMARY KEY (id)
);
ALTER TABLE public.kiosque_etat ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.mois_clotures (
  mois date NOT NULL,
  cloture boolean DEFAULT false NOT NULL,
  cloture_le timestamp with time zone,
  cloture_par text,
  exporte_le timestamp with time zone,
  exporte_par text,
  export_perime boolean DEFAULT false NOT NULL,
  CONSTRAINT mois_clotures_pkey PRIMARY KEY (mois),
  CONSTRAINT mois_clotures_mois_check CHECK ((EXTRACT(day FROM mois) = (1)::numeric))
);
ALTER TABLE public.mois_clotures ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.ot_fiches (
  id bigint GENERATED BY DEFAULT AS IDENTITY NOT NULL,
  code_planning text NOT NULL,
  numero_module text DEFAULT ''::text NOT NULL,
  agence text DEFAULT ''::text NOT NULL,
  type_module text DEFAULT ''::text NOT NULL,
  commentaire text DEFAULT ''::text NOT NULL,
  numero_ot text,
  statut text DEFAULT 'brouillon'::text NOT NULL,
  notes text DEFAULT ''::text NOT NULL,
  total_ht numeric,
  saisi_par text DEFAULT ''::text NOT NULL,
  cree_le timestamp with time zone DEFAULT now() NOT NULL,
  modifie_le timestamp with time zone DEFAULT now() NOT NULL,
  valide_par text,
  valide_le timestamp with time zone,
  envoye_le timestamp with time zone,
  documents jsonb,
  stock_le timestamp with time zone,
  modele text DEFAULT 'module'::text NOT NULL,
  chiffrage_id bigint,
  etabli jsonb,
  montant_force jsonb,
  CONSTRAINT ot_fiches_code_planning_check CHECK ((btrim(code_planning) <> ''::text)),
  CONSTRAINT ot_fiches_modele_check CHECK ((modele = ANY (ARRAY['module'::text, 'container'::text, 'etabli'::text]))),
  CONSTRAINT ot_fiches_numero_ot_key UNIQUE (numero_ot),
  CONSTRAINT ot_fiches_pkey PRIMARY KEY (id),
  CONSTRAINT ot_fiches_statut_check CHECK ((statut = ANY (ARRAY['brouillon'::text, 'a_valider'::text, 'validee'::text, 'envoyee'::text, 'annulee'::text])))
);
ALTER TABLE public.ot_fiches ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.ot_forfait_pieces (
  lettre text NOT NULL,
  ref text NOT NULL,
  qte numeric NOT NULL,
  CONSTRAINT ot_forfait_pieces_pkey PRIMARY KEY (lettre, ref),
  CONSTRAINT ot_forfait_pieces_qte_check CHECK ((qte > (0)::numeric)),
  CONSTRAINT ot_forfait_pieces_ref_check CHECK ((btrim(ref) <> ''::text))
);
ALTER TABLE public.ot_forfait_pieces ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.ot_forfaits (
  lettre text NOT NULL,
  intitule text NOT NULL,
  mo numeric DEFAULT 0 NOT NULL,
  prix_piece numeric DEFAULT 0 NOT NULL,
  modifie_le timestamp with time zone DEFAULT now() NOT NULL,
  mo_base numeric,
  ordre integer,
  type text DEFAULT 'module'::text NOT NULL,
  CONSTRAINT ot_forfaits_lettre_check CHECK ((btrim(lettre) <> ''::text)),
  CONSTRAINT ot_forfaits_pkey PRIMARY KEY (lettre),
  CONSTRAINT ot_forfaits_type_check CHECK ((type = ANY (ARRAY['module'::text, 'container'::text, 'etabli'::text])))
);
ALTER TABLE public.ot_forfaits ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.ot_historique (
  id bigint GENERATED ALWAYS AS IDENTITY NOT NULL,
  numero text,
  code_planning text,
  numero_module text,
  agence text,
  type_lettre text,
  date_fin date,
  annee integer,
  mois integer,
  total numeric(12,2),
  CONSTRAINT ot_historique_pkey PRIMARY KEY (id)
);
ALTER TABLE public.ot_historique ENABLE ROW LEVEL SECURITY;
CREATE TABLE public.ot_historique_import (
  id integer DEFAULT 1 NOT NULL,
  colonnes jsonb,
  nb integer,
  fichier text,
  importe_par text,
  importe_le timestamp with time zone,
  CONSTRAINT ot_historique_import_id_check CHECK ((id = 1)),
  CONSTRAINT ot_historique_import_pkey PRIMARY KEY (id)
);
ALTER TABLE public.ot_historique_import ENABLE ROW LEVEL SECURITY;
CREATE TABLE public.ot_lignes (
  id bigint GENERATED BY DEFAULT AS IDENTITY NOT NULL,
  fiche_id bigint NOT NULL,
  ordre integer DEFAULT 0 NOT NULL,
  bloc text NOT NULL,
  ref text,
  libelle text DEFAULT ''::text NOT NULL,
  quantite numeric,
  unite text DEFAULT 'u'::text NOT NULL,
  occasion boolean DEFAULT false NOT NULL,
  mo_saisi numeric,
  prix_piece_saisi numeric,
  origine text DEFAULT 'atelier'::text NOT NULL,
  mo_unitaire numeric,
  prix_piece_unitaire numeric,
  CONSTRAINT ot_lignes_bloc_check CHECK ((bloc = ANY (ARRAY['pieces'::text, 'sanitaire'::text, 'diverses'::text, 'travaux'::text]))),
  CONSTRAINT ot_lignes_origine_check CHECK ((origine = ANY (ARRAY['atelier'::text, 'office'::text, 'prevu'::text, 'bureau'::text]))),
  CONSTRAINT ot_lignes_pkey PRIMARY KEY (id),
  CONSTRAINT ot_lignes_quantite_check CHECK ((quantite >= (0)::numeric))
);
ALTER TABLE public.ot_lignes ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.ot_parametres (
  cle text NOT NULL,
  valeur numeric NOT NULL,
  libelle text DEFAULT ''::text NOT NULL,
  CONSTRAINT ot_parametres_cle_check CHECK ((btrim(cle) <> ''::text)),
  CONSTRAINT ot_parametres_pkey PRIMARY KEY (cle)
);
ALTER TABLE public.ot_parametres ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.ot_references (
  ref text NOT NULL,
  description text DEFAULT ''::text NOT NULL,
  categorie text DEFAULT ''::text NOT NULL,
  prix_achat numeric,
  op_code text,
  op_libelle text,
  mo numeric,
  mo_base numeric,
  temps_min numeric,
  unite text DEFAULT 'unité'::text NOT NULL,
  prix_piece numeric,
  qte_defaut numeric,
  ref_fabricant text,
  modifie_le timestamp with time zone DEFAULT now() NOT NULL,
  mo_plafond numeric,
  mode text,
  coef_fourniture numeric DEFAULT 1 NOT NULL,
  ordre integer,
  coef_stock numeric DEFAULT 1 NOT NULL,
  CONSTRAINT ot_references_coef_fourniture_check CHECK ((coef_fourniture > (0)::numeric)),
  CONSTRAINT ot_references_coef_stock_check CHECK ((coef_stock > (0)::numeric)),
  CONSTRAINT ot_references_mo_plafond_check CHECK ((mo_plafond >= (0)::numeric)),
  CONSTRAINT ot_references_mode_check CHECK ((mode = ANY (ARRAY['temps'::text, 'base'::text, 'heure'::text, 'minute'::text, 'impose'::text]))),
  CONSTRAINT ot_references_pkey PRIMARY KEY (ref),
  CONSTRAINT ot_references_ref_check CHECK ((btrim(ref) <> ''::text))
);
ALTER TABLE public.ot_references ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.ot_sans_ot (
  code_planning text NOT NULL,
  motif text NOT NULL,
  detail text DEFAULT ''::text NOT NULL,
  par text DEFAULT ''::text NOT NULL,
  le timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT ot_sans_ot_code_check CHECK ((btrim(code_planning) <> ''::text)),
  CONSTRAINT ot_sans_ot_motif_check CHECK ((motif = ANY (ARRAY['vente'::text, 'epave'::text, 'ferraillage'::text, 'sans_travaux'::text, 'autre'::text]))),
  CONSTRAINT ot_sans_ot_pkey PRIMARY KEY (code_planning)
);
ALTER TABLE public.ot_sans_ot ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.ot_tarifs_journal (
  id bigint GENERATED BY DEFAULT AS IDENTITY NOT NULL,
  le timestamp with time zone DEFAULT now() NOT NULL,
  par text DEFAULT ''::text NOT NULL,
  type text NOT NULL,
  cle text NOT NULL,
  avant jsonb,
  apres jsonb,
  CONSTRAINT ot_tarifs_journal_pkey PRIMARY KEY (id),
  CONSTRAINT ot_tarifs_journal_type_check CHECK ((type = ANY (ARRAY['reference'::text, 'forfait'::text, 'parametre'::text])))
);
ALTER TABLE public.ot_tarifs_journal ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.ot_tarifs_photos (
  id bigint GENERATED BY DEFAULT AS IDENTITY NOT NULL,
  le timestamp with time zone DEFAULT now() NOT NULL,
  par text DEFAULT ''::text NOT NULL,
  motif text DEFAULT ''::text NOT NULL,
  taux_horaire numeric,
  taux_base numeric,
  refs jsonb NOT NULL,
  forfaits jsonb NOT NULL,
  CONSTRAINT ot_tarifs_photos_pkey PRIMARY KEY (id)
);
ALTER TABLE public.ot_tarifs_photos ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.pin_essais (
  id bigint DEFAULT nextval('pin_essais_id_seq'::regclass) NOT NULL,
  at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
  auth_user_id uuid NOT NULL,
  resultat text NOT NULL,
  CONSTRAINT pin_essais_pkey PRIMARY KEY (id),
  CONSTRAINT pin_essais_resultat_check CHECK ((resultat = ANY (ARRAY['echec'::text, 'ok'::text, 'deblocage'::text])))
);
ALTER TABLE public.pin_essais ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.planning_lignes (
  feuille text NOT NULL,
  cle text NOT NULL,
  rang integer NOT NULL,
  ligne integer,
  slct boolean DEFAULT false NOT NULL,
  code text NOT NULL,
  chantier text,
  agence text,
  code_module text,
  modele text,
  description text,
  date_cible text,
  debut timestamp with time zone,
  fin timestamp with time zone,
  livraison_prevue date,
  livraison_note text,
  grutage boolean DEFAULT false NOT NULL,
  en_cours boolean DEFAULT false NOT NULL,
  a_controler boolean DEFAULT false NOT NULL,
  termine boolean DEFAULT false NOT NULL,
  mail boolean DEFAULT false NOT NULL,
  cmd boolean DEFAULT false NOT NULL,
  parti boolean DEFAULT false NOT NULL,
  de_cote boolean DEFAULT false NOT NULL,
  code_demande text,
  commande text,
  lv text,
  lien_dossier text,
  brut jsonb NOT NULL,
  empreinte text NOT NULL,
  cree_le timestamp with time zone DEFAULT now() NOT NULL,
  maj_le timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT planning_lignes_pkey PRIMARY KEY (feuille, cle),
  CONSTRAINT planning_lignes_feuille_check CHECK ((feuille = ANY (ARRAY['planning'::text, 'archive'::text])))
);
ALTER TABLE public.planning_lignes ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.planning_miroir_etat (
  feuille text NOT NULL,
  synchro_le timestamp with time zone,
  lignes integer,
  ecrites integer,
  retirees integer,
  sans_code integer,
  doublons integer,
  duree_ms integer,
  erreur text,
  CONSTRAINT planning_miroir_etat_pkey PRIMARY KEY (feuille)
);
ALTER TABLE public.planning_miroir_etat ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.planning_saisies (
  id bigint DEFAULT nextval('planning_saisies_id_seq'::regclass) NOT NULL,
  le timestamp with time zone DEFAULT now() NOT NULL,
  par text,
  feuille text,
  plage text,
  colonne integer,
  ligne integer,
  nb_cellules integer,
  code text,
  avant text,
  apres text,
  genre text DEFAULT 'saisie'::text NOT NULL,
  CONSTRAINT planning_saisies_pkey PRIMARY KEY (id)
);
ALTER TABLE public.planning_saisies ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.planning_signal (
  id smallint NOT NULL,
  maj_le timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT planning_signal_pkey PRIMARY KEY (id),
  CONSTRAINT planning_signal_id_check CHECK ((id = 1))
);
ALTER TABLE public.planning_signal ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.pointages (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  employe_id uuid NOT NULL,
  type text NOT NULL,
  horodatage timestamp with time zone DEFAULT now() NOT NULL,
  source text DEFAULT 'kiosque'::text NOT NULL,
  valide boolean DEFAULT true NOT NULL,
  raison_modif text,
  modifie_par text,
  modifie_le timestamp with time zone,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  horodatage_origine timestamp with time zone,
  CONSTRAINT pointages_pkey PRIMARY KEY (id),
  CONSTRAINT pointages_source_check CHECK ((source = ANY (ARRAY['kiosque'::text, 'nfc'::text, 'admin'::text, 'auto'::text, 'nfc_differe'::text]))),
  CONSTRAINT pointages_type_check CHECK ((type = ANY (ARRAY['ENTREE'::text, 'SORTIE'::text, 'PAUSE_DEBUT'::text, 'PAUSE_FIN'::text])))
);
ALTER TABLE public.pointages ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.remunerations (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  contrat_id uuid NOT NULL,
  employe_id uuid NOT NULL,
  date_effet date NOT NULL,
  classe_num smallint NOT NULL,
  taux_horaire numeric(10,2) NOT NULL,
  heures_semaine numeric NOT NULL,
  heures_sup_semaine numeric DEFAULT 0 NOT NULL,
  poste text,
  motif text NOT NULL,
  note text,
  saisi_par text,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT remunerations_pkey PRIMARY KEY (id),
  CONSTRAINT remunerations_classe_num_check CHECK (((classe_num >= 1) AND (classe_num <= 18))),
  CONSTRAINT remunerations_motif_check CHECK ((motif = ANY (ARRAY['debut_contrat'::text, 'augmentation_individuelle'::text, 'augmentation_generale'::text, 'changement_classe'::text, 'avenant'::text, 'minimum_conventionnel'::text, 'correction'::text]))),
  CONSTRAINT remunerations_taux_horaire_check CHECK ((taux_horaire >= (0)::numeric))
);
ALTER TABLE public.remunerations ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.rh_journal (
  id bigint DEFAULT nextval('rh_journal_id_seq'::regclass) NOT NULL,
  at timestamp with time zone DEFAULT now() NOT NULL,
  auteur text NOT NULL,
  employe_id uuid,
  action text NOT NULL,
  motif text,
  CONSTRAINT rh_journal_pkey PRIMARY KEY (id)
);
ALTER TABLE public.rh_journal ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.rh_parametres_temps (
  id boolean DEFAULT true NOT NULL,
  semaine_cheval text DEFAULT 'fin'::text NOT NULL,
  heures_ref numeric DEFAULT 35 NOT NULL,
  heures_25 numeric DEFAULT 8 NOT NULL,
  cp_annuels numeric DEFAULT 25 NOT NULL,
  debut_pointage date,
  CONSTRAINT rh_parametres_temps_pkey PRIMARY KEY (id),
  CONSTRAINT rh_parametres_temps_id_check CHECK (id),
  CONSTRAINT rh_parametres_temps_semaine_cheval_check CHECK ((semaine_cheval = ANY (ARRAY['fin'::text, 'debut'::text])))
);
ALTER TABLE public.rh_parametres_temps ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.semaines_validees (
  employe_id uuid NOT NULL,
  semaine_debut date NOT NULL,
  valide_le timestamp with time zone DEFAULT now() NOT NULL,
  valide_par text,
  CONSTRAINT semaines_validees_pkey PRIMARY KEY (employe_id, semaine_debut)
);
ALTER TABLE public.semaines_validees ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.stock_articles (
  ref text NOT NULL,
  description text DEFAULT ''::text NOT NULL,
  famille text DEFAULT ''::text NOT NULL,
  fournisseur text DEFAULT ''::text NOT NULL,
  ref_fourn text DEFAULT ''::text NOT NULL,
  prix_ht numeric,
  seuil numeric,
  actif boolean DEFAULT true NOT NULL,
  date_import date,
  date_modif date,
  ordre bigint GENERATED BY DEFAULT AS IDENTITY NOT NULL,
  delai_appro integer,
  CONSTRAINT stock_articles_delai_appro_check CHECK (((delai_appro >= 0) AND (delai_appro <= 365))),
  CONSTRAINT stock_articles_ordre_key UNIQUE (ordre),
  CONSTRAINT stock_articles_pkey PRIMARY KEY (ref),
  CONSTRAINT stock_articles_ref_check CHECK ((btrim(ref) <> ''::text)),
  CONSTRAINT stock_articles_seuil_check CHECK ((seuil >= (0)::numeric))
);
ALTER TABLE public.stock_articles ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.stock_favoris (
  ref text NOT NULL,
  ordre bigint GENERATED BY DEFAULT AS IDENTITY NOT NULL,
  CONSTRAINT stock_favoris_pkey PRIMARY KEY (ref)
);
ALTER TABLE public.stock_favoris ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.stock_fournisseurs (
  fournisseur text NOT NULL,
  delai_appro integer NOT NULL,
  date_modif date DEFAULT CURRENT_DATE NOT NULL,
  CONSTRAINT stock_fournisseurs_delai_appro_check CHECK (((delai_appro >= 0) AND (delai_appro <= 365))),
  CONSTRAINT stock_fournisseurs_fournisseur_check CHECK ((btrim(fournisseur) <> ''::text)),
  CONSTRAINT stock_fournisseurs_pkey PRIMARY KEY (fournisseur)
);
ALTER TABLE public.stock_fournisseurs ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.stock_lv_liens (
  op_key text NOT NULL,
  numero text NOT NULL,
  display text NOT NULL,
  date timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT stock_lv_liens_pkey PRIMARY KEY (op_key)
);
ALTER TABLE public.stock_lv_liens ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.stock_mouvements (
  id bigint GENERATED BY DEFAULT AS IDENTITY NOT NULL,
  date timestamp with time zone DEFAULT now() NOT NULL,
  ref text NOT NULL,
  type text NOT NULL,
  quantite numeric NOT NULL,
  utilisateur text DEFAULT ''::text NOT NULL,
  note text DEFAULT ''::text NOT NULL,
  operation uuid,
  CONSTRAINT stock_mouvements_pkey PRIMARY KEY (id),
  CONSTRAINT stock_mouvements_ref_check CHECK ((btrim(ref) <> ''::text)),
  CONSTRAINT stock_mouvements_type_check CHECK ((type = ANY (ARRAY['entrée'::text, 'sortie'::text, 'inventaire'::text])))
);
ALTER TABLE public.stock_mouvements ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.stock_mouvements_supprimes (
  id bigint GENERATED BY DEFAULT AS IDENTITY NOT NULL,
  mouvement jsonb NOT NULL,
  supprime_le timestamp with time zone DEFAULT now() NOT NULL,
  supprime_par text DEFAULT ''::text NOT NULL,
  CONSTRAINT stock_mouvements_supprimes_pkey PRIMARY KEY (id)
);
ALTER TABLE public.stock_mouvements_supprimes ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.stock_prix (
  id bigint GENERATED BY DEFAULT AS IDENTITY NOT NULL,
  ref text NOT NULL,
  prix_ht numeric,
  date_effet date DEFAULT CURRENT_DATE NOT NULL,
  source text DEFAULT ''::text NOT NULL,
  enregistre_le timestamp with time zone DEFAULT now() NOT NULL,
  CONSTRAINT stock_prix_pkey PRIMARY KEY (id)
);
ALTER TABLE public.stock_prix ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.voyages (
  id uuid DEFAULT gen_random_uuid() NOT NULL,
  numero_lv text NOT NULL,
  type text DEFAULT 'LV'::text NOT NULL,
  date_creation timestamp with time zone DEFAULT now() NOT NULL,
  destination text NOT NULL,
  poids numeric,
  ml numeric,
  grutage boolean DEFAULT false NOT NULL,
  commentaire text,
  transporteur text,
  parti boolean DEFAULT false NOT NULL,
  parti_le timestamp with time zone,
  created_at timestamp with time zone DEFAULT now() NOT NULL,
  updated_at timestamp with time zone DEFAULT now() NOT NULL,
  marchandises_desc text,
  destination_adresse text,
  destination_lat numeric,
  destination_lon numeric,
  livraison_prevue date,
  livraison_type text,
  livraison_min date,
  livraison_max date,
  CONSTRAINT voyages_livraison_type_check CHECK (((livraison_type IS NULL) OR (livraison_type = ANY (ARRAY['le'::text, 'avant'::text, 'apartir'::text, 'semaine'::text, 'aucune'::text])))),
  CONSTRAINT voyages_numero_lv_key UNIQUE (numero_lv),
  CONSTRAINT voyages_pkey PRIMARY KEY (id),
  CONSTRAINT voyages_type_check CHECK ((type = ANY (ARRAY['LV'::text, 'CMR'::text])))
);
ALTER TABLE public.voyages ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.voyages_annules (
  numero_lv text NOT NULL,
  type text,
  date_creation timestamp with time zone,
  destination text,
  destination_adresse text,
  poids numeric,
  ml numeric,
  grutage boolean,
  commentaire text,
  marchandises_desc text,
  livraison_prevue date,
  parti boolean,
  parti_le timestamp with time zone,
  doc_annexe text,
  commande text,
  conducteur text,
  immat_moteur text,
  immat_semi text,
  expediteur text,
  convoi boolean,
  pdf_url text,
  annulee_le timestamp with time zone DEFAULT now() NOT NULL,
  annulee_par text,
  motif text NOT NULL,
  remplacee_par text,
  livraison_type text,
  livraison_min date,
  livraison_max date,
  CONSTRAINT voyages_annules_pkey PRIMARY KEY (numero_lv)
);
ALTER TABLE public.voyages_annules ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.voyages_internes (
  numero_lv text NOT NULL,
  doc_annexe text,
  commande text,
  conducteur text,
  immat_moteur text,
  immat_semi text,
  expediteur text,
  convoi boolean DEFAULT false NOT NULL,
  pdf_url text,
  CONSTRAINT voyages_internes_pkey PRIMARY KEY (numero_lv)
);
ALTER TABLE public.voyages_internes ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.widget_jetons (
  id bigint GENERATED ALWAYS AS IDENTITY NOT NULL,
  employe_id uuid NOT NULL,
  jeton_hash text NOT NULL,
  cree_le timestamp with time zone DEFAULT now() NOT NULL,
  dernier_usage timestamp with time zone,
  revoque_le timestamp with time zone,
  CONSTRAINT widget_jetons_jeton_hash_key UNIQUE (jeton_hash),
  CONSTRAINT widget_jetons_pkey PRIMARY KEY (id)
);
ALTER TABLE public.widget_jetons ENABLE ROW LEVEL SECURITY;
