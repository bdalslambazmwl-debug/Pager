import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const emailPattern = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

Deno.serve(async (req: Request) => {
  const respond = (body: Record<string, unknown>, status = 200) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });

  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return respond({ error: "Method not allowed" }, 405);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const authorization = req.headers.get("Authorization");

  if (!supabaseUrl || !anonKey || !serviceRoleKey || !authorization) {
    return respond({ error: "Server authentication is not configured" }, 500);
  }

  try {
    const userClient = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: authData, error: authError } = await userClient.auth.getUser();
    if (authError || !authData.user) return respond({ error: "Authentication required" }, 401);

    const payload = await req.json().catch(() => null);
    const action = payload?.action;
    const restaurantId = payload?.restaurant_id;
    if (!uuidPattern.test(String(restaurantId || ""))) {
      return respond({ error: "معرّف المطعم غير صحيح." }, 400);
    }
    if (!["list", "invite", "remove"].includes(action)) {
      return respond({ error: "الطلب غير معروف." }, 400);
    }

    const adminClient = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

    const { data: ownerMembership, error: ownerError } = await adminClient
      .from("staff")
      .select("user_id")
      .eq("user_id", authData.user.id)
      .eq("restaurant_id", restaurantId)
      .eq("role", "owner")
      .maybeSingle();

    if (ownerError || !ownerMembership) {
      return respond({ error: "هذه العملية متاحة لمالك المطعم فقط." }, 403);
    }

    if (action === "list") {
      const { data: rows, error: listError } = await adminClient
        .from("staff")
        .select("user_id,role")
        .eq("restaurant_id", restaurantId)
        .eq("role", "cashier");

      if (listError) return respond({ error: "تعذر تحميل قائمة الكاشيرات." }, 500);

      const cashiers = await Promise.all((rows || []).map(async row => {
        const { data } = await adminClient.auth.admin.getUserById(row.user_id);
        return { user_id: row.user_id, role: row.role, email: data?.user?.email || "" };
      }));
      return respond({ success: true, cashiers });
    }

    if (action === "remove") {
      const userId = payload?.user_id;
      if (!uuidPattern.test(String(userId || ""))) {
        return respond({ error: "حساب الكاشير غير صحيح." }, 400);
      }
      const { data: removed, error: removeError } = await adminClient
        .from("staff")
        .delete()
        .eq("user_id", userId)
        .eq("restaurant_id", restaurantId)
        .eq("role", "cashier")
        .select("user_id");

      if (removeError) return respond({ error: "تعذرت إزالة الكاشير." }, 500);
      if (!removed?.length) return respond({ error: "لم يتم العثور على هذا الكاشير في المطعم." }, 404);
      return respond({ success: true, message: "تمت إزالة الكاشير من المطعم." });
    }

    const email = typeof payload?.email === "string" ? payload.email.trim().toLowerCase() : "";
    if (!emailPattern.test(email)) return respond({ error: "أدخل بريدًا إلكترونيًا صحيحًا." }, 400);

    const { data: usersPage, error: usersError } = await adminClient.auth.admin.listUsers({
      page: 1,
      perPage: 1000,
    });
    if (usersError) return respond({ error: "تعذر التحقق من البريد الإلكتروني." }, 500);

    const existingUser = (usersPage?.users || []).find(
      user => (user.email || "").toLowerCase() === email
    );

    let cashierUser = existingUser;
    let invitedNewUser = false;

    if (existingUser) {
      const { data: memberships, error: membershipsError } = await adminClient
        .from("staff")
        .select("restaurant_id,role")
        .eq("user_id", existingUser.id);

      if (membershipsError) return respond({ error: "تعذر التحقق من ارتباط الحساب بالمطاعم." }, 500);

      if ((memberships || []).some(row => row.restaurant_id === restaurantId)) {
        return respond({ error: "هذا البريد مرتبط بالفعل بهذا المطعم." }, 409);
      }
      if ((memberships || []).length) {
        return respond({
          error: "هذا الحساب مرتبط بمطعم آخر. استخدم بريدًا مخصصًا لهذا الكاشير.",
        }, 409);
      }
    } else {
      const { data: invitation, error: inviteError } =
        await adminClient.auth.admin.inviteUserByEmail(email, {
          redirectTo: "https://pager-order-git-admin-dashboard-development-pager5.vercel.app/index.html",
        });
      if (inviteError || !invitation?.user) {
        return respond({ error: inviteError?.message || "تعذر إرسال دعوة الكاشير." }, 400);
      }
      cashierUser = invitation.user;
      invitedNewUser = true;
    }

    const { error: staffError } = await adminClient.from("staff").insert({
      user_id: cashierUser.id,
      restaurant_id: restaurantId,
      role: "cashier",
    });

    if (staffError) {
      if (invitedNewUser) await adminClient.auth.admin.deleteUser(cashierUser.id);
      if (staffError.code === "23505") {
        return respond({ error: "هذا الحساب مضاف بالفعل ككاشير." }, 409);
      }
      return respond({ error: "تعذرت إضافة الكاشير إلى المطعم." }, 500);
    }

    return respond({
      success: true,
      message: invitedNewUser
        ? "تم إرسال دعوة الكاشير إلى البريد الإلكتروني."
        : "تم ربط الحساب الحالي ككاشير في المطعم.",
    });
  } catch (_error) {
    return respond({ error: "حدث خطأ غير متوقع أثناء إدارة الكاشيرات." }, 500);
  }
});
