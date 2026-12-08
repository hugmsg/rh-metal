import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

// Crée le compte PRO d'un salarié pour la Consultation RH (2026-12-08, décision de Hugo) et
// l'invite par e-mail (adresse pro) à choisir son mot de passe. Distinct du compte perso
// (activer-portail, email_perso → portail salarié) : employes.auth_user_id_suivi + email_pro.
// L'accès lui-même est donné ensuite par la RPC definir_lecteur_rh (journalisée).
//
// Autorisation dans le code (verify_jwt=false comme activer-portail) : l'appelant doit fournir
// un Authorization: Bearer <jwt> valide, résolu vers un employé is_rh_admin (compte perso).
// Pas de cas « bootstrap » ici : il faut déjà un administrateur.
//
// Déployé via MCP Supabase (deploy_edge_function) — ce fichier est la copie source.

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

function json(body: unknown, status: number) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });

  try {
    const { employe_id, email } = await req.json();
    if (!employe_id) return json({ ok: false, message: "employe_id requis" }, 400);
    const mail = String(email || "").trim().toLowerCase();
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(mail)) return json({ ok: false, message: "Adresse e-mail pro invalide." }, 400);

    let cleSecrete = "";
    try { cleSecrete = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") || "{}")["default"] || ""; } catch (_) { /* absente */ }
    if (!cleSecrete) return json({ ok: false, message: "Erreur serveur (clé secrète absente)" }, 500);
    const supabaseAdmin = createClient(Deno.env.get("SUPABASE_URL")!, cleSecrete);

    const jwt = (req.headers.get("Authorization") || "").replace("Bearer ", "");
    if (!jwt) return json({ ok: false, message: "Non authentifié" }, 401);
    const { data: { user } } = await supabaseAdmin.auth.getUser(jwt);
    if (!user) return json({ ok: false, message: "Non authentifié" }, 401);
    const { data: caller } = await supabaseAdmin
      .from("employes").select("is_rh_admin, supprime").eq("auth_user_id", user.id).maybeSingle();
    if (!caller?.is_rh_admin || caller.supprime) return json({ ok: false, message: "Réservé aux administrateurs RH" }, 403);

    const { data: emp } = await supabaseAdmin
      .from("employes").select("id, supprime, email_perso, auth_user_id_suivi")
      .eq("id", employe_id).maybeSingle();
    if (!emp || emp.supprime) return json({ ok: false, message: "Salarié introuvable" }, 404);
    if (emp.auth_user_id_suivi) return json({ ok: true, deja: true }, 200);
    if (emp.email_perso && String(emp.email_perso).trim().toLowerCase() === mail)
      return json({ ok: false, message: "C'est son adresse perso : le compte de suivi doit utiliser l'adresse pro." }, 400);

    const { count, error: errDoublon } = await supabaseAdmin
      .from("employes").select("id", { count: "exact", head: true })
      .ilike("email_pro", mail).neq("id", employe_id);
    if (errDoublon) return json({ ok: false, message: "Erreur serveur" }, 500);
    if ((count ?? 0) > 0) return json({ ok: false, message: "Cette adresse pro est déjà utilisée par un autre salarié." }, 400);

    const { data: invited, error } = await supabaseAdmin.auth.admin.inviteUserByEmail(mail);
    if (error || !invited?.user) {
      const m = /already|registered|exists/i.test(error?.message || "")
        ? "Un compte existe déjà avec cette adresse."
        : (error?.message || "Échec de l'invitation");
      return json({ ok: false, message: m }, 400);
    }

    const { error: errMaj } = await supabaseAdmin.from("employes")
      .update({ auth_user_id_suivi: invited.user.id, email_pro: mail }).eq("id", employe_id);
    if (errMaj) return json({ ok: false, message: "Compte créé mais non rattaché : " + errMaj.message }, 500);

    return json({ ok: true }, 200);
  } catch (e) {
    return json({ ok: false, message: String(e) }, 500);
  }
});
