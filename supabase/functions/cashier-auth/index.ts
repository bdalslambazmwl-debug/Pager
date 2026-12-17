import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const respond = (body: Record<string, unknown>, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json", "Cache-Control": "no-store, max-age=0", "Pragma": "no-cache" },
  });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return respond({ error: "Method not allowed" }, 405);
  }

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
      Deno.env.get("SUPABASE_PUBLISHABLE_KEYS") ??
      Deno.env.get("SUPABASE_ANON_KEY")
    );

    const secret = readKey(
      Deno.env.get("SUPABASE_SECRET_KEYS") ??
      Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")
    );

    if (!url || !publishable || !secret) {
      return respond({ error: "Server configuration missing" }, 500);
    }

    const payload = await req.json().catch(() => null);

    const username =
      typeof payload?.username === "string"
        ? payload.username.trim().toLowerCase()
        : "";

    const password =
      typeof payload?.password === "string"
        ? payload.password
        : "";

    const isLegacyEmailLogin = username.includes("@");
    const validLogin = isLegacyEmailLogin
      ? /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(username)
      : /^[a-z0-9._-]{3,24}$/.test(username);

    if (!validLogin || !password || password.length > 72) {
      return respond({
        error: "اسم المستخدم أو البريد الإلكتروني أو كلمة المرور غير صحيحة."
      }, 401);
    }

    // Supabase secret API keys are passed in apikey, not Authorization.
    const adminFetch: typeof fetch = (input, init) => {
      const headers = new Headers(init?.headers);
      if (secret.startsWith("sb_secret_")) {
        headers.delete("Authorization");
      }
      return fetch(input, { ...init, headers });
    };
    const lookup = createClient(url, secret, {
      auth: {
        persistSession: false,
        autoRefreshToken: false,
      },
      global: { fetch: adminFetch },
    });

    const auth = createClient(url, publishable, {
      auth: {
        persistSession: false,
        autoRefreshToken: false,
      },
    });

    // تسجيل الدخول باستخدام اسم المستخدم
    const { data, error } = await auth.auth.signInWithPassword({
      email: isLegacyEmailLogin ? username : username + "@cashier.raneen.invalid",
      password,
    });

    if (error || !data.session || !data.user) {
      return respond({
        error: "اسم المستخدم أو كلمة المرور غير صحيحة."
      }, 401);
    }

    // التأكد من أن الحساب موجود ونشط ويتبع نفس مستخدم Auth
    const { data: account, error: lookupError } = await lookup
      .from("cashier_accounts")
      .select("user_id, username, restaurant_id, branch_id, is_active")
      .eq("user_id", data.user.id)
      .maybeSingle();

    if (
      lookupError ||
      !account ||
      account.is_active !== true ||
      account.user_id !== data.user.id ||
      (!isLegacyEmailLogin && account.username !== username)
    ) {
      return respond({
        error: "اسم المستخدم أو كلمة المرور غير صحيحة."
      }, 401);
    }

    const { data: staffLink, error: staffError } = await lookup
      .from("staff")
      .select("restaurant_id, branch_id")
      .eq("user_id", data.user.id)
      .eq("restaurant_id", account.restaurant_id)
      .eq("role", "cashier")
      .maybeSingle();

    if (
      staffError ||
      !staffLink?.branch_id ||
      staffLink.restaurant_id !== account.restaurant_id ||
      staffLink.branch_id !== account.branch_id
    ) {
      return respond({
        error: "حسابك غير مرتبط بفرع بعد. اطلب من مالك المطعم تعيين الفرع لك."
      }, 403);
    }

    return respond({ session: data.session, branch_id: staffLink.branch_id });

  } catch (error) {
    console.error("cashier-auth failed", error);

    return respond({
      error: "تعذر تسجيل الدخول حاليًا."
    }, 500);
  }
});
