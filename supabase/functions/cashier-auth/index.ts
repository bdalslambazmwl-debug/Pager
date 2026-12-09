import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const respond = (body: Record<string, unknown>, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return respond({ error: "Method not allowed" }, 405);

  try {
    const url = Deno.env.get("SUPABASE_URL");
    const readKey = (raw: string | undefined) => {
      if (!raw) return "";
      try {
        const parsed = JSON.parse(raw);
        return typeof parsed === "string" ? parsed : parsed.default ?? "";
      } catch {
        return raw;
      }
    };
    const publishable = readKey(
      Deno.env.get("SUPABASE_PUBLISHABLE_KEYS") ?? Deno.env.get("SUPABASE_ANON_KEY"),
    );
    const secret = readKey(
      Deno.env.get("SUPABASE_SECRET_KEYS") ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),
    );
    if (!url || !publishable || !secret) return respond({ error: "Server configuration missing" }, 500);

    const payload = await req.json().catch(() => null);
    const username = typeof payload?.username === "string" ? payload.username.trim().toLowerCase() : "";
    const password = typeof payload?.password === "string" ? payload.password : "";
    if (!/^[a-z0-9._-]{3,24}$/.test(username) || !password || password.length > 72) {
      return respond({ error: "اسم المستخدم أو كلمة المرور غير صحيحة." }, 401);
    }

    // Username-to-email mapping stays on the server and is never returned to the browser.
    const adminFetch: typeof fetch = (input, init) => {
      const headers = new Headers(init?.headers);
      headers.delete("Authorization");
      return fetch(input, { ...init, headers });
    };
    const lookup = createClient(url, secret, {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { fetch: adminFetch },
    });
    // Always route syntactically valid attempts through Supabase Auth first,
    // including unknown usernames, so Auth's built-in sign-in rate limits apply.
    const auth = createClient(url, publishable, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data, error } = await auth.auth.signInWithPassword({
      email: username + "@cashier.raneen.invalid",
      password,
    });
    if (error || !data.session) {
      return respond({ error: "اسم المستخدم أو كلمة المرور غير صحيحة." }, 401);
    }

    const { data: account, error: lookupError } = await lookup
      .from("cashier_accounts").select("is_active")
      .eq("username", username).maybeSingle();

    if (lookupError || !account || account.is_active !== true) {
      return respond({ error: "اسم المستخدم أو كلمة المرور غير صحيحة." }, 401);
    }

    return respond({ session: data.session });
  } catch (error) {
    console.error("cashier-auth failed", error);
    return respond({ error: "تعذر تسجيل الدخول حاليًا." }, 500);
  }
});
