// admin-users: lets an admin create salesperson accounts and reset passwords.
// Requires the caller's JWT; checks the caller is an active admin in public.profiles.
import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const url = Deno.env.get("SUPABASE_URL")!;
  const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false },
  });

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: who, error: whoErr } = await admin.auth.getUser(token);
  if (whoErr || !who?.user) return json({ error: "Not signed in" }, 401);
  const { data: me } = await admin.from("profiles").select("is_admin, active").eq("id", who.user.id).single();
  if (!me?.is_admin || !me?.active) return json({ error: "Admins only" }, 403);

  let body: any;
  try { body = await req.json(); } catch { return json({ error: "Bad JSON" }, 400); }

  if (body.action === "create") {
    const email = String(body.email ?? "").trim().toLowerCase();
    const password = String(body.password ?? "");
    const full_name = String(body.full_name ?? "").trim();
    if (!email || password.length < 8 || !full_name)
      return json({ error: "Name, email and a password of 8+ characters are required" }, 400);
    const { data, error } = await admin.auth.admin.createUser({
      email, password, email_confirm: true, user_metadata: { full_name },
    });
    if (error) return json({ error: error.message }, 400);
    const { error: pErr } = await admin.from("profiles").upsert({
      id: data.user.id, email, full_name, is_admin: !!body.is_admin, active: true,
    });
    if (pErr) return json({ error: pErr.message }, 400);
    return json({ id: data.user.id });
  }

  if (body.action === "set_password") {
    const password = String(body.password ?? "");
    if (!body.user_id || password.length < 8) return json({ error: "user_id and 8+ character password required" }, 400);
    const { error } = await admin.auth.admin.updateUserById(body.user_id, { password, email_confirm: true });
    if (error) return json({ error: error.message }, 400);
    return json({ ok: true });
  }

  return json({ error: "Unknown action" }, 400);
});
