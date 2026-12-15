import { createClient } from "npm:@supabase/supabase-js@2";
import { drainNotificationOutbox } from "../_shared/outbox.ts";

const headers = {
  "Access-Control-Allow-Origin": Deno.env.get("APP_ORIGIN") ?? "https://atrangiboy-star.github.io",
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
  if (!authorization?.startsWith("Bearer ")) return reply({ error: "Sign in first" }, 401);
  const url = Deno.env.get("SUPABASE_URL")!;
  const publicKey = Deno.env.get("SUPABASE_ANON_KEY")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const caller = createClient(url, publicKey, { global: { headers: { Authorization: authorization } } });
  const admin = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: userData, error } = await caller.auth.getUser();
  if (error || !userData.user) return reply({ error: "Your session is invalid or expired" }, 401);
  const { data: assurance } = await caller.auth.mfa.getAuthenticatorAssuranceLevel();
  if (assurance?.currentLevel !== "aal2") return reply({ error: "Complete authenticator verification first" }, 403);
  const { data: profile } = await admin.from("profiles").select("role,email,is_active").eq("id", userData.user.id).maybeSingle();
  if (!profile?.is_active || !["Super Admin", "Administrator"].includes(profile.role) && profile.email?.toLowerCase() !== "amaan.d@mindtechb2b.com") {
    return reply({ error: "Only an active workspace administrator can process notices" }, 403);
  }
  try {
    const body = await request.json().catch(() => ({})) as { action?: string; id?: string };
    if (body.action === "retry") {
      if (!body.id) return reply({ error: "Choose a failed notification" }, 400);
      const { data: reset, error: resetError } = await admin.from("notification_outbox")
        .update({ status: "pending", claimed_at: null, last_error: null })
        .eq("id", body.id).eq("status", "failed").select("id").maybeSingle();
      if (resetError) return reply({ error: resetError.message }, 500);
      if (!reset) return reply({ error: "Only a failed notification can be retried" }, 409);
    }
    const result = await drainNotificationOutbox(admin);
    return reply({ ...result, message: result.configured ? "Notification queue processed" : "Queued notices are saved; add RESEND_API_KEY and MAIL_FROM to enable delivery" });
  } catch (error) {
    return reply({ error: String(error) }, 500);
  }
});
