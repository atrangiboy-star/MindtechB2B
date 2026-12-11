import { createClient } from "npm:@supabase/supabase-js@2";
import { drainNotificationOutbox } from "../_shared/outbox.ts";

const projectUrl = Deno.env.get("SUPABASE_URL")!;
const publicKey = Deno.env.get("SUPABASE_ANON_KEY")!;
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const appOrigin = Deno.env.get("APP_ORIGIN") ?? "https://atrangiboy-star.github.io";
const appRedirect = Deno.env.get("APP_REDIRECT_URL") ?? "https://atrangiboy-star.github.io/MindtechB2B/";
const headers = {
  "Access-Control-Allow-Origin": appOrigin,
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Vary": "Origin",
};
const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), {
  status,
  headers: { ...headers, "Content-Type": "application/json" },
});

Deno.serve(async request => {
  if (request.method === "OPTIONS") return new Response("ok", { headers });
  if (request.method !== "POST") return reply({ error: "Method not allowed" }, 405);
  const authorization = request.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return reply({ error: "Sign in as a workspace administrator" }, 401);

  const caller = createClient(projectUrl, publicKey, { global: { headers: { Authorization: authorization } } });
  const admin = createClient(projectUrl, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: userData, error: userError } = await caller.auth.getUser();
  if (userError || !userData.user) return reply({ error: "Your session is invalid or expired" }, 401);
  const { data: assurance } = await caller.auth.mfa.getAuthenticatorAssuranceLevel();
  if (assurance?.currentLevel !== "aal2") return reply({ error: "Complete authenticator verification first" }, 403);
  const { data: actor } = await admin.from("profiles").select("id,email,full_name,role,is_active").eq("id", userData.user.id).maybeSingle();
  if (!actor?.is_active || !["Super Admin", "Administrator"].includes(actor.role) && actor.email?.toLowerCase() !== "amaan.d@mindtechb2b.com") {
    return reply({ error: "Only an active workspace administrator can manage users" }, 403);
  }

  try {
    const body = await request.json() as { action?: string; userId?: string; email?: string; fullName?: string };
    if (body.action === "invite") {
      const email = String(body.email ?? "").trim().toLowerCase();
      if (!/^[^\s@]+@mindtechb2b\.com$/.test(email)) return reply({ error: "Invitations are limited to @mindtechb2b.com accounts" }, 400);
      const { data, error } = await admin.auth.admin.inviteUserByEmail(email, {
        redirectTo: appRedirect,
        data: { full_name: String(body.fullName ?? "").trim(), invited_by_name: actor.full_name || actor.email, invited_by_email: actor.email },
      });
      if (error) return reply({ error: error.message }, 400);
      let emailResult = { configured: false, sent: 0, failed: 0, pending: null as number | null };
      try { emailResult = await drainNotificationOutbox(admin); } catch { /* invitation is already sent by Supabase Auth */ }
      return reply({ userId: data.user?.id, message: "Invitation created", notifications: emailResult });
    }

    const userId = String(body.userId ?? "");
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(userId)) return reply({ error: "Choose a valid member" }, 400);
    if (userId === actor.id) return reply({ error: "You cannot deactivate or remove your own account" }, 400);
    const { data: target } = await admin.from("profiles").select("id,email,role,is_active").eq("id", userId).maybeSingle();
    if (!target) return reply({ error: "Member account was not found" }, 404);
    if (body.action === "sync-status") {
      const { error: authError } = await admin.auth.admin.updateUserById(userId, { ban_duration: target.is_active ? "none" : "876000h" });
      if (authError) return reply({ error: `Profile is saved but Auth access could not be synchronized: ${authError.message}` }, 502);
      let notifications = { configured: false, sent: 0, failed: 0, pending: null as number | null };
      try { notifications = await drainNotificationOutbox(admin); } catch { /* delivery remains visible in outbox history */ }
      return reply({ message: target.is_active ? "Member portal access restored" : "Member portal access revoked", notifications });
    }
    const { data: activeProfiles } = await admin.from("profiles").select("role,email").eq("is_active", true);
    const activeAdminCount = (activeProfiles ?? []).filter(profile => ["Super Admin", "Administrator"].includes(profile.role) || profile.email?.toLowerCase() === "amaan.d@mindtechb2b.com").length;
    const targetIsAdmin = ["Super Admin", "Administrator"].includes(target.role) || target.email?.toLowerCase() === "amaan.d@mindtechb2b.com";
    if (body.action === "deactivate" && targetIsAdmin && target.is_active && activeAdminCount <= 1) return reply({ error: "The last active administrator cannot be deactivated" }, 409);
    if (body.action === "remove" && targetIsAdmin && activeAdminCount === 0) return reply({ error: "Keep at least one active administrator in the workspace" }, 409);

    if (body.action === "deactivate" || body.action === "activate") {
      const activating = body.action === "activate";
      const { error } = await caller.from("profiles").update({
        is_active: activating,
        deactivated_at: activating ? null : new Date().toISOString(),
        deactivated_by: activating ? null : actor.id,
      }).eq("id", userId);
      if (error) return reply({ error: error.message }, 403);
      const { error: authError } = await admin.auth.admin.updateUserById(userId, { ban_duration: activating ? "none" : "876000h" });
      if (authError) return reply({ error: `Portal access was updated, but Auth session enforcement failed: ${authError.message}` }, 502);
      let notifications = { configured: false, sent: 0, failed: 0, pending: null as number | null };
      try { notifications = await drainNotificationOutbox(admin); } catch { /* delivery remains visible in outbox history */ }
      return reply({ message: activating ? "Member reactivated" : "Member deactivated and signed out on all devices", notifications });
    }

    if (body.action === "remove") {
      if (target.is_active) return reply({ error: "Deactivate the member before permanent removal" }, 409);
      const { error: actorError } = await admin.from("profiles").update({ deactivated_by: actor.id }).eq("id", userId);
      if (actorError) return reply({ error: `Could not preserve the removal actor in the audit history: ${actorError.message}` }, 500);
      await admin.from("department_access").delete().eq("email", target.email);
      await admin.from("board_access").delete().eq("email", target.email);
      await admin.from("task_access").delete().eq("email", target.email);
      await admin.from("timehub_team_access").delete().or(`manager_user_id.eq.${userId},employee_user_id.eq.${userId}`);
      const { error } = await admin.auth.admin.deleteUser(userId);
      if (error) return reply({ error: error.message }, 502);
      let notifications = { configured: false, sent: 0, failed: 0, pending: null as number | null };
      try { notifications = await drainNotificationOutbox(admin); } catch { /* delivery remains visible in outbox history */ }
      return reply({ message: "User permanently removed; historical task records, comments, and audit snapshots were retained", notifications });
    }

    return reply({ error: "Unsupported user action" }, 400);
  } catch (error) {
    return reply({ error: String(error) }, 400);
  }
});
