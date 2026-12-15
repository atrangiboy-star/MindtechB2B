import type { SupabaseClient } from "npm:@supabase/supabase-js@2";

type OutboxEntry = {
  id: string;
  recipient_email: string;
  event_type: string;
  payload: Record<string, unknown>;
  attempts: number;
};

const escapeHtml = (value: unknown) => String(value ?? "").replace(/[&<>"']/g, character => ({
  "&": "&amp;",
  "<": "&lt;",
  ">": "&gt;",
  '"': "&quot;",
  "'": "&#39;",
}[character]!));

export async function drainNotificationOutbox(admin: SupabaseClient, limit = 30) {
  const apiKey = Deno.env.get("RESEND_API_KEY");
  const from = Deno.env.get("MAIL_FROM");
  if (!apiKey || !from) return { configured: false, sent: 0, failed: 0, pending: null };

  const staleClaim = new Date(Date.now() - 10 * 60 * 1000).toISOString();
  await admin.from("notification_outbox").update({ status: "pending", claimed_at: null, last_error: "Delivery claim expired; safe retry queued." })
    .eq("status", "sending").lt("claimed_at", staleClaim);

  const { data, error } = await admin.from("notification_outbox")
    .select("id,recipient_email,event_type,payload,attempts")
    .eq("status", "pending")
    .order("created_at", { ascending: true })
    .limit(limit);
  if (error) throw error;

  let sent = 0;
  let failed = 0;
  for (const entry of (data ?? []) as OutboxEntry[]) {
    const { data: claimed, error: claimError } = await admin.from("notification_outbox")
      .update({ status: "sending", claimed_at: new Date().toISOString(), attempts: entry.attempts + 1, last_error: null })
      .eq("id", entry.id)
      .eq("status", "pending")
      .select("id")
      .maybeSingle();
    if (claimError || !claimed) continue;

    const event = entry.event_type.replaceAll("_", " ");
    const details = Object.entries(entry.payload ?? {})
      .filter(([key, value]) => key !== "occurred_at" && value !== "" && value !== null && value !== undefined)
      .map(([key, value]) => `<tr><td style="padding:8px 12px;color:#667085">${escapeHtml(key.replaceAll("_", " "))}</td><td style="padding:8px 12px;font-weight:600">${escapeHtml(value)}</td></tr>`)
      .join("");
    const occurredAt = entry.payload?.occurred_at
      ? new Date(String(entry.payload.occurred_at)).toLocaleString("en-IN", { timeZone: "Asia/Kolkata" })
      : new Date().toLocaleString("en-IN", { timeZone: "Asia/Kolkata" });
    const invitationInstructions = event.includes("invite")
      ? `<div style="margin:18px 0;padding:16px;border-radius:10px;background:#fff8df"><strong>Finish setting up your account</strong><p style="margin:7px 0 0">Open the secure invitation email from Supabase and follow its activation link. Then sign in with your @mindtechb2b.com account and set up your authenticator code.</p><a href="${escapeHtml(Deno.env.get("APP_REDIRECT_URL") ?? "https://atrangiboy-star.github.io/MindtechB2B/")}" style="display:inline-block;margin-top:12px;padding:10px 14px;border-radius:7px;background:#203fe8;color:#fff;text-decoration:none;font-weight:700">Open MindTech Workflow</a></div>`
      : "";

    try {
      const response = await fetch("https://api.resend.com/emails", {
        method: "POST",
          headers: { Authorization: `Bearer ${apiKey}`, "Content-Type": "application/json", "Idempotency-Key": entry.id },
        body: JSON.stringify({
          from,
          to: [entry.recipient_email],
          subject: `MindTech Workflow · ${event}`,
          html: `<div style="font-family:Arial,sans-serif;max-width:620px;margin:auto;color:#17243d"><div style="padding:24px 28px;background:#1736ed;color:#fff;border-radius:16px 16px 0 0"><strong style="font-size:20px">MindTech<span style="color:#ffc400">B2B</span></strong><div style="margin-top:8px;opacity:.85">Workspace access update</div></div><div style="padding:28px;border:1px solid #e4e9f4;border-top:0;border-radius:0 0 16px 16px"><h2 style="margin:0 0 10px;text-transform:capitalize">${escapeHtml(event)}</h2><p>A change was made to your MindTech Workflow account or access.</p>${invitationInstructions}<table style="width:100%;border-collapse:collapse;background:#f7f9fd">${details}<tr><td style="padding:8px 12px;color:#667085">Date and time (IST)</td><td style="padding:8px 12px;font-weight:600">${escapeHtml(occurredAt)}</td></tr></table><p style="margin-top:24px;color:#667085;font-size:13px">If you did not expect this change, contact your workspace administrator.</p></div></div>`,
        }),
      });
      if (!response.ok) throw new Error(`Email provider returned ${response.status}: ${(await response.text()).slice(0, 500)}`);
      await admin.from("notification_outbox").update({ status: "sent", sent_at: new Date().toISOString(), claimed_at: null, last_error: null }).eq("id", entry.id);
      sent += 1;
    } catch (error) {
      await admin.from("notification_outbox").update({ status: "failed", claimed_at: null, last_error: String(error).slice(0, 1000) }).eq("id", entry.id);
      failed += 1;
    }
  }

  return { configured: true, sent, failed, pending: Math.max(0, (data?.length ?? 0) - sent - failed) };
}
