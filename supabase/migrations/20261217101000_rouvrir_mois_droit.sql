-- 2026-12-17 : _rouvrir_mois_de_semaine est une fonction interne, sans contrôle de rôle, appelée
-- par deverrouiller_semaine_pour (SECURITY DEFINER, donc non concernée). Un compte connecté
-- quelconque pouvait l'appeler directement et rouvrir un mois clôturé.

REVOKE ALL ON FUNCTION public._rouvrir_mois_de_semaine(date, text) FROM PUBLIC, anon, authenticated;
