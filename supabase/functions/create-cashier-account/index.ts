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
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const authorization = req.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return json({ error: "تسجيل الدخول مطلوب." }, 401);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    return json({ error: "إعدادات الخادم غير مكتملة." }, 500);
  }

  try {
    const callerClient = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: userData, error: userError } = await callerClient.auth.getUser();
    if (userError || !userData.user) return json({ error: "جلسة الدخول غير صالحة." }, 401);

    // Use the same authorization RPC as admin.html so the dashboard and
    // Edge Function cannot disagree about who is a platform administrator.
    const { data: isPlatformAdmin, error: permissionError } =
      await callerClient.rpc("is_platform_admin");
    if (permissionError || isPlatformAdmin !== true) {
      return json({ error: "هذه العملية متاحة لمدير المنصة فقط." }, 403);
    }

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

    const body = await req.json();
    const restaurantId = String(body.restaurant_id || "");
    const branchId = String(body.branch_id || "");
    const username = String(body.username || "").trim().toLowerCase();
    const password = String(body.password || "");

    if (!restaurantId || !branchId) return json({ error: "اختر المطعم والفرع." }, 400);
    if (!/^[a-z0-9._-]{3,32}$/.test(username)) {
      return json({ error: "اسم المستخدم من 3 إلى 32 حرفًا: إنجليزي صغير أو أرقام أو . _ -" }, 400);
    }
    if (password.length < 8) return json({ error: "كلمة المرور يجب ألا تقل عن 8 خانات." }, 400);

    const { data: branch, error: branchError } = await admin
      .from("branches")
      .select("id,restaurant_id,name")
      .eq("id", branchId)
      .eq("restaurant_id", restaurantId)
      .maybeSingle();
    if (branchError || !branch) {
      console.error("Cashier branch lookup failed", {
        project_host: new URL(supabaseUrl).host,
        restaurant_id: restaurantId,
        branch_id: branchId,
        error: branchError?.message || null,
        code: branchError?.code || null,
        details: branchError?.details || null,
        hint: branchError?.hint || null,
      });
      return json({
        error: "تعذر التحقق من الفرع.",
        diagnostic: {
          project_host: new URL(supabaseUrl).host,
          restaurant_id: restaurantId,
          branch_id: branchId,
          database_error: branchError?.message || null,
          database_code: branchError?.code || null,
        },
      }, 400);
    }

    const email = `${username}@cashier.raneen.invalid`;
    const { data: created, error: createError } = await admin.auth.admin.createUser({
      email,
      password,
      email_confirm: true,
      user_metadata: { username, account_type: "cashier" },
    });
    if (createError || !created.user) {
      return json({ error: createError?.message || "تعذر إنشاء حساب الدخول." }, 400);
    }

    const { error: staffError } = await admin.from("staff").insert({
      user_id: created.user.id,
      restaurant_id: restaurantId,
      branch_id: branchId,
      username,
      role: "cashier",
    });

    if (staffError) {
      await admin.auth.admin.deleteUser(created.user.id);
      const message = staffError.code === "23505"
        ? "اسم المستخدم مستخدم من قبل. اختر اسمًا آخر."
        : staffError.message;
      return json({ error: message }, 400);
    }

    return json({
      success: true,
      username,
      restaurant_id: restaurantId,
      branch_id: branchId,
      branch_name: branch.name,
    });
  } catch (error) {
    return json({ error: error instanceof Error ? error.message : "حدث خطأ غير متوقع." }, 500);
  }
});
