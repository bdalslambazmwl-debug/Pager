
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const json = (body: Record<string, unknown>, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return json({ error: "Method not allowed" }, 405);
  }

  const authorization = req.headers.get("Authorization");

  if (!authorization?.startsWith("Bearer ")) {
    return json({ error: "تسجيل الدخول مطلوب." }, 401);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    return json({ error: "إعدادات الخادم غير مكتملة." }, 500);
  }

  try {
    const caller = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    });

    const { data: userData, error: userError } =
      await caller.auth.getUser();

    if (userError || !userData.user) {
      return json({ error: "جلسة الدخول غير صالحة." }, 401);
    }

    const { data: isAdmin, error: permissionError } =
      await caller.rpc("is_platform_admin");

    if (permissionError || isAdmin !== true) {
      return json({
        error: "هذه العملية متاحة لمدير المنصة فقط."
      }, 403);
    }

    const body = await req.json();
    const userId = String(body.user_id || "").trim();
    const password = String(body.password || "");

    if (!userId) {
      return json({ error: "اختر حساب الكاشير." }, 400);
    }

    if (password.length < 8 || password.length > 72) {
      return json({
        error: "كلمة المرور يجب أن تكون من 8 إلى 72 خانة."
      }, 400);
    }

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

    const { data: cashier, error: cashierError } = await admin
      .from("staff")
      .select("user_id")
      .eq("user_id", userId)
      .eq("role", "cashier")
      .maybeSingle();

    if (cashierError) {
      return json({ error: "تعذر التحقق من حساب الكاشير." }, 500);
    }

    if (!cashier) {
      return json({
        error: "الحساب المحدد ليس حساب كاشير مسجلًا."
      }, 404);
    }

    const { error: updateError } =
      await admin.auth.admin.updateUserById(userId, { password });

    if (updateError) {
      return json({
        error: updateError.message || "تعذر تغيير كلمة المرور."
      }, 400);
    }

    return json({
      success: true,
      message: "تم تغيير كلمة مرور حساب الكاشير المحدد."
    });

  } catch (error) {
    console.error(
      "Cashier password change failed:",
      error instanceof Error ? error.message : error
    );

    return json({
      error: "حدث خطأ غير متوقع أثناء تغيير كلمة المرور."
    }, 500);
  }
});
