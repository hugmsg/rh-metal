-- Audit A3 (ouvert depuis octobre 2026, traité le 2026-12-21 avec l'accord de Hugo) :
-- le rôle anon (clé publique, sans connexion) gardait les droits par défaut de Supabase sur les tables RH
-- (lecture d'employes / jours fériés, écriture et TRUNCATE sur 13 tables). Aucun écran ne s'en sert :
-- rh-metal passe par ses fonctions (RPC), le kiosque est connecté avec son compte dédié, le portail
-- transporteur ne lit pas ces tables. La protection ne reposait que sur les règles RLS : on retire les droits.
REVOKE ALL ON TABLE
  public.conges, public.contrats, public.cp_ajustements, public.employes,
  public.heures_corrections, public.heures_journalieres, public.jours_feries, public.jours_feries_annees,
  public.jours_statut, public.mois_clotures, public.rh_journal, public.rh_parametres_temps,
  public.semaines_validees, public.pointages,
  public.employes_actifs_vue, public.en_service_vue, public.heures_rapport_vue,
  public.pointages_rapport_vue, public.pointages_today_vue
FROM anon;
