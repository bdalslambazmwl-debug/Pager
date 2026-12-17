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

function readKeys() {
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
    Deno.env.get("SUPABASE_ANON_KEY"),
  );

  const secret = readKey(
    Deno.env.get("SUPABASE_SECRET_KEYS") ??
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),
  );

  return { publishable, secret };
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return respond({ error: "Method not allowed" }, 405);
  }

  const authorization = req.headers.get("Authorization");
  const url = Deno.env.get("SUPABASE_URL");

  if (!authorization || !url) {
    return respond({ error: "Authentication required" }, 401);
  }

  try {
    const { publishable, secret } = readKeys();

    if (!publishable || !secret) {
      return respond({ error: "Server configuration missing" }, 500);
    }

    const userClient = createClient(url, publishable, {
      global: {
        headers: { Authorization: authorization },
      },
      auth: {
        persistSession: false,
        autoRefreshToken: false,
      },
    });

    const { data: userData, error: userError } =
      await userClient.auth.getUser();

    if (userError || !userData.user) {
      return respond({ error: "Authentication required" }, 401);
    }

    // Supabase secret API keys are passed in apikey, not Authorization.
    const adminFetch: typeof fetch = (input, init) => {
      const headers = new Headers(init?.headers);
      if (secret.startsWith("sb_secret_")) {
        headers.delete("Authorization");
      }
      return fetch(input, { ...init, headers });
    };
    const admin = createClient(url, secret, {
      auth: {
        persistSession: false,
        autoRefreshToken: false,
      },
      global: { fetch: adminFetch },
    });

    const payload = await req.json().catch(() => null);

    const restaurantId =
      typeof payload?.restaurant_id === "string"
        ? payload.restaurant_id
        : "";

    const action = payload?.action;

    if (
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(
        restaurantId,
      )
    ) {
      return respond({ error: "مطعم غير صالح." }, 400);
    }

    // تحقق من نوع إدارة المطعم قبل أي عملية تستخدم صلاحية الخدمة.
    const { data: restaurant, error: restaurantError } = await admin
      .from("restaurants")
      .select("management_mode")
      .eq("id", restaurantId)
      .maybeSingle();

    if (restaurantError || !restaurant) {
      console.error("cashier-management restaurant lookup failed", {
        restaurant_id: restaurantId,
        code: restaurantError?.code ?? null,
        message: restaurantError?.message ?? null,
        details: restaurantError?.details ?? null,
        hint: restaurantError?.hint ?? null,
        found: Boolean(restaurant),
      });
      return respond({
        error: "تعذر التحقق من المطعم.",
        diagnostic: {
          restaurant_id_received: restaurantId,
          database_code: restaurantError?.code ?? null,
          database_message: restaurantError?.message ?? null,
          restaurant_found: Boolean(restaurant),
        },
      }, 404);
    }

    // تحديد مدير المنصة من جلسة المستخدم نفسها، وليس من بيانات يرسلها العميل.
    const { data: isPlatformAdmin, error: platformAdminError } =
      await userClient.rpc("is_platform_admin");

    if (platformAdminError) {
      console.error("platform admin check failed", platformAdminError);
      return respond({ error: "تعذر التحقق من صلاحيات مدير المنصة." }, 500);
    }

    const platformAdmin = isPlatformAdmin === true;

    if (
      restaurant.management_mode === "managed_by_raneen" &&
      !platformAdmin
    ) {
      return respond({
        error: "إدارة هذا المطعم تتم بواسطة فريق رنين.",
      }, 403);
    }

    // مدير المنصة يستطيع الإدارة؛ غير ذلك يلزم أن يكون مالكًا أو مديرًا للمطعم.
    if (!platformAdmin) {
      const { data: staff, error: staffError } = await admin
        .from("staff")
        .select("role")
        .eq("user_id", userData.user.id)
        .eq("restaurant_id", restaurantId)
        .maybeSingle();

      if (
        staffError ||
        !staff ||
        !["owner", "manager"].includes(staff.role)
      ) {
        return respond({
          error: "ليس لديك صلاحية إدارة كاشيري هذا المطعم.",
        }, 403);
      }
    }

    // عرض حسابات الكاشير.
    if (action === "list") {
      const { data, error } = await admin
        .from("cashier_accounts")
        .select("id,username,is_active,branch_id,created_at")
        .eq("restaurant_id", restaurantId)
        .order("created_at", { ascending: true });

      if (error) {
        console.error("cashier list failed", error);
        return respond({
          error: "فشل جلب حسابات الكاشير من قاعدة البيانات.",
          database_error: error.message,
          database_code: error.code ?? null,
          database_hint: error.hint ?? null,
        }, 500);
      }

      return respond({ accounts: data ?? [] });
    }

    // إنشاء حساب كاشير.
    if (action === "create") {
      const username =
        typeof payload?.username === "string"
          ? payload.username.trim().toLowerCase()
          : "";

      const password =
        typeof payload?.password === "string"
          ? payload.password
          : "";
      const branchId =
        typeof payload?.branch_id === "string" ? payload.branch_id : "";

      if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(branchId)) {
        return respond({ error: "يجب اختيار فرع للكاشير." }, 400);
      }
      const { data: branch, error: branchError } = await admin
        .from("branches")
        .select("id")
        .eq("id", branchId)
        .eq("restaurant_id", restaurantId)
        .maybeSingle();
      if (branchError || !branch) {
        return respond({ error: "الفرع المحدد لا يتبع هذا المطعم." }, 400);
      }

      if (!/^[a-z0-9._-]{3,24}$/.test(username)) {
        return respond({
          error:
            "اسم المستخدم يجب أن يكون 3–24 حرفًا إنجليزيًا صغيرًا أو رقمًا أو (._-).",
        }, 400);
      }

      if (password.length < 8 || password.length > 72) {
        return respond({
          error: "كلمة المرور يجب أن تكون من 8 إلى 72 حرفًا.",
        }, 400);
      }

      const syntheticEmail =
        username + "@cashier.raneen.invalid";

      const { data: created, error: createError } =
        await admin.auth.admin.createUser({
          email: syntheticEmail,
          password,
          email_confirm: true,
          user_metadata: {
            account_type: "cashier",
            restaurant_id: restaurantId,
          },
        });

      if (createError || !created.user) {
        const duplicate =
          /already|registered|exists/i.test(
            createError?.message ?? "",
          );

        return respond({
          error: duplicate
            ? "اسم المستخدم مستخدم مسبقًا."
            : "تعذر إنشاء حساب الكاشير.",
        }, duplicate ? 409 : 400);
      }

      const userId = created.user.id;

      const { error: accountError } = await admin
        .from("cashier_accounts")
        .insert({
          username,
          restaurant_id: restaurantId,
          branch_id: branchId,
          user_id: userId,
          is_active: true,
        });

      if (accountError) {
        console.error("cashier account insert failed", accountError);

        await admin.auth.admin.deleteUser(userId);

        const duplicate = accountError.code === "23505";
        const limit =
          /at most two cashier accounts per branch|branch can have at most two cashier/i.test(accountError.message);

        return respond({
          error: duplicate
            ? "اسم المستخدم مستخدم مسبقًا."
            : limit
              ? "لا يمكن إضافة أكثر من كاشيرين لهذا الفرع."
              : "تعذر حفظ حساب الكاشير.",
        }, duplicate || limit ? 409 : 500);
      }

      const { error: linkError } = await admin
        .from("staff")
        .insert({
          user_id: userId,
          restaurant_id: restaurantId,
          branch_id: branchId,
          role: "cashier",
        });

      if (linkError) {
        console.error("cashier staff link failed", linkError);

        await admin
          .from("cashier_accounts")
          .delete()
          .eq("user_id", userId);

        await admin.auth.admin.deleteUser(userId);

        return respond({
          error: "تعذر ربط حساب الكاشير بالمطعم.",
        }, 500);
      }

      return respond({
        success: true,
        username,
      });
    }

    // تعيين أو تغيير فرع الكاشير.
    if (action === "set_branch") {
      const accountId = typeof payload?.account_id === "string" ? payload.account_id : "";
      const branchId = typeof payload?.branch_id === "string" ? payload.branch_id : "";
      if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(branchId)) {
        return respond({ error: "اختر فرعًا صحيحًا." }, 400);
      }
      // تشخيص تعيين الفرع: نبحث بالمعرّف وحده أولاً ثم نقارن المطعم.
      // هذا يوضح هل وصل معرّف فرع/مطعم مختلف دون تغيير أي بيانات.
      const { data: branch, error: branchError } = await admin
        .from("branches")
        .select("id,restaurant_id,name")
        .eq("id", branchId)
        .maybeSingle();

      if (branchError) {
        console.error("set_branch lookup failed", {
          branch_id: branchId,
          restaurant_id: restaurantId,
          code: branchError.code,
          message: branchError.message,
        });
        return respond({
          error: "تعذر التحقق من الفرع في قاعدة البيانات.",
          diagnostic: {
            branch_id_received: branchId,
            restaurant_id_received: restaurantId,
            database_code: branchError.code ?? null,
            database_message: branchError.message,
          },
        }, 500);
      }

      if (!branch) {
        return respond({
          error: "معرّف الفرع المرسل غير موجود في قاعدة البيانات.",
          diagnostic: {
            branch_id_received: branchId,
            restaurant_id_received: restaurantId,
            branch_found: false,
          },
        }, 400);
      }

      if (branch.restaurant_id !== restaurantId) {
        return respond({
          error: "الفرع موجود لكنه مرتبط بمعرّف مطعم مختلف.",
          diagnostic: {
            branch_id_received: branchId,
            restaurant_id_received: restaurantId,
            branch_restaurant_id: branch.restaurant_id,
            branch_name: branch.name,
          },
        }, 400);
      }

      const { data: account, error: accountError } = await admin
        .from("cashier_accounts")
        .select("id,user_id,is_active")
        .eq("id", accountId).eq("restaurant_id", restaurantId).maybeSingle();
      if (accountError || !account) return respond({ error: "حساب الكاشير غير موجود." }, 404);

      const { error: assignmentError } = await admin.rpc("manage_cashier_assignment_v2", {
        p_user_id: account.user_id,
        p_restaurant_id: restaurantId,
        p_branch_id: branchId,
        p_active: account.is_active,
      });
      if (assignmentError) {
        const branchLimit =
          /at most two cashier accounts per branch|branch can have at most two cashier/i.test(assignmentError.message);
        return respond({
          error: branchLimit
            ? "لا يمكن نقل الكاشير: الفرع المحدد لديه كاشيران بالفعل."
            : "تعذر تحديث فرع الكاشير. لم يتم اعتماد أي تغيير.",
        }, branchLimit ? 409 : 500);
      }
      return respond({ success: true, branch_id: branchId });
    }

    // تغيير كلمة مرور الكاشير.
    if (action === "set_password") {
      const accountId =
        typeof payload?.account_id === "string"
          ? payload.account_id
          : "";

      const password =
        typeof payload?.password === "string"
          ? payload.password
          : "";

      if (password.length < 8 || password.length > 72) {
        return respond({
          error: "كلمة المرور يجب أن تكون من 8 إلى 72 حرفًا.",
        }, 400);
      }

      const { data: account, error: accountError } =
        await admin
          .from("cashier_accounts")
          .select("id,user_id,branch_id,is_active")
          .eq("id", accountId)
          .eq("restaurant_id", restaurantId)
          .maybeSingle();

      if (accountError || !account) {
        return respond({
          error: "حساب الكاشير غير موجود.",
        }, 404);
      }

      const { error: passwordError } =
        await admin.auth.admin.updateUserById(
          account.user_id,
          { password },
        );

      if (passwordError) {
        console.error("cashier password update failed", passwordError);
        return respond({
          error: "تعذر تحديث كلمة المرور.",
        }, 500);
      }

      return respond({ success: true });
    }

    // تفعيل أو إيقاف حساب الكاشير.
    if (action === "set_active") {
      const accountId =
        typeof payload?.account_id === "string"
          ? payload.account_id
          : "";

      const active = payload?.active === true;

      const { data: account, error: accountError } =
        await admin
          .from("cashier_accounts")
          .select("id,user_id,branch_id")
          .eq("id", accountId)
          .eq("restaurant_id", restaurantId)
          .maybeSingle();

      if (accountError || !account) {
        return respond({
          error: "حساب الكاشير غير موجود.",
        }, 404);
      }

      const { error: assignmentError } = await admin.rpc("manage_cashier_assignment_v2", {
        p_user_id: account.user_id,
        p_restaurant_id: restaurantId,
        p_branch_id: account.branch_id,
        p_active: active,
      });

      if (assignmentError) {
        console.error("cashier assignment update failed", assignmentError);
        return respond({
          error: active
            ? "تعذر تفعيل الكاشير. تأكد من تعيين فرع له."
            : "تعذر إيقاف الكاشير. لم يتم اعتماد أي تغيير.",
        }, 500);
      }

      return respond({
        success: true,
        is_active: active,
      });
    }

    return respond({ error: "طلب غير معروف." }, 400);

  } catch (error) {
    console.error("cashier-management failed", error);

    return respond({
      error: "حدث خطأ غير متوقع.",
    }, 500);
  }
});
