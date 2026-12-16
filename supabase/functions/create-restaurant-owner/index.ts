import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  const respond = (body: Record<string, unknown>, status = 200) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });

  if (req.method !== "POST") {
    return respond({ error: "Method not allowed" }, 405);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const authorization = req.headers.get("Authorization");

  const readKey = (raw: string | undefined) => {
    if (!raw) return "";
    try {
      const parsed = JSON.parse(raw);
      return typeof parsed === "string" ? parsed : parsed.default ?? "";
    } catch {
      return raw;
    }
  };

  const publishableKey = readKey(
    Deno.env.get("SUPABASE_PUBLISHABLE_KEYS") ??
    Deno.env.get("SUPABASE_ANON_KEY"),
  );
  const secretKey = readKey(
    Deno.env.get("SUPABASE_SECRET_KEYS") ??
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),
  );

  if (!supabaseUrl || !publishableKey || !secretKey || !authorization) {
    return respond({ error: "Supabase URL, publishable key, secret key, or user authorization is missing" }, 500);
  }

  try {
    const userClient = createClient(supabaseUrl, publishableKey, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: userData, error: userError } = await userClient.auth.getUser();

    if (userError || !userData.user) {
      return respond({ error: "Authentication required" }, 401);
    }

    const { data: isAdmin, error: adminCheckError } =
      await userClient.rpc("is_platform_admin");

    if (adminCheckError || isAdmin !== true) {
      return respond({ error: "Platform administrator permission required" }, 403);
    }

    const payload = await req.json().catch(() => null);
    const restaurantId = payload?.restaurant_id;
    const email = typeof payload?.email === "string"
      ? payload.email.trim().toLowerCase()
      : "";

    if (
      typeof restaurantId !== "string" ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(restaurantId) ||
      !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)
    ) {
      return respond({ error: "Valid restaurant and email are required" }, 400);
    }

    // New Supabase secret API keys must be sent in the apikey header only.
    // Remove the SDK's default Authorization: Bearer <secret-key> header.
    const adminFetch: typeof fetch = (input, init) => {
      const headers = new Headers(init?.headers);
      if (secretKey.startsWith("sb_secret_")) {
        headers.delete("Authorization");
      }
      return fetch(input, { ...init, headers });
    };
    const adminClient = createClient(supabaseUrl, secretKey, {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { fetch: adminFetch },
    });

    // Avoid direct SELECT on public.restaurants: staging may restrict it.
    // The staff upsert below relies on the restaurant_id foreign key, which
    // rejects unknown restaurant IDs without needing a separate table read.

    // Reuse an existing account only when it is already an owner of another restaurant.
    // This prevents accidentally turning a cashier-only account into an owner.
    let existingUser: { id: string; email?: string } | null = null;
    for (let page = 1; page <= 100; page++) {
      const { data: usersPage, error: usersError } =
        await adminClient.auth.admin.listUsers({ page, perPage: 1000 });
      if (usersError) {
        return respond({ error: "Could not check existing account: " + usersError.message }, 500);
      }
      existingUser = usersPage.users.find(
        (user) => (user.email || "").trim().toLowerCase() === email
      ) || null;
      if (existingUser || usersPage.users.length < 1000) break;
    }

    if (existingUser) {
      const [
        { data: otherOwnerRow, error: otherOwnerError },
        { data: sameRestaurantOwner, error: sameOwnerError },
      ] = await Promise.all([
        adminClient
          .from("staff")
          .select("restaurant_id")
          .eq("user_id", existingUser.id)
          .eq("role", "owner")
          .neq("restaurant_id", restaurantId)
          .limit(1)
          .maybeSingle(),
        adminClient
          .from("staff")
          .select("restaurant_id")
          .eq("user_id", existingUser.id)
          .eq("role", "owner")
          .eq("restaurant_id", restaurantId)
          .limit(1)
          .maybeSingle(),
      ]);

      if (otherOwnerError || sameOwnerError) {
        console.error("Could not verify existing owner account", {
          otherOwnerError,
          sameOwnerError,
        });
        return respond({ error: "تعذر التحقق من حساب المالك الموجود." }, 500);
      }

      // The owner dashboard intentionally supports one restaurant per account.
      // Check directly for any owner link to a different restaurant.
      const linkedToAnotherRestaurant = Boolean(otherOwnerRow);
      if (linkedToAnotherRestaurant) {
        return respond({
          error: "هذا الحساب مرتبط بمطعم آخر. استخدم بريدًا مستقلًا لهذا المطعم.",
          code: "OWNER_ALREADY_LINKED_TO_ANOTHER_RESTAURANT",
        }, 409);
      }

      // Only an existing owner of this same restaurant, or the authenticated
      // platform administrator's own account for staging, may be reused.
      if (
        existingUser.id !== userData.user.id &&
        !sameRestaurantOwner
      ) {
        return respond({
          error: "هذا البريد مسجل، لكنه ليس حساب مالك مطعم. لم يتم إجراء أي تغيير.",
          code: "EXISTING_ACCOUNT_NOT_OWNER",
        }, 409);
      }

      const { error: linkError } = await adminClient.from("staff").upsert({
        user_id: existingUser.id,
        restaurant_id: restaurantId,
        role: "owner",
      }, { onConflict: "user_id,restaurant_id" });

      if (linkError) {
        return respond({ error: "Could not link existing owner: " + linkError.message }, 500);
      }

      return respond({
        success: true,
        linked_existing_account: true,
        message: "تم ربط حساب المالك الموجود بالمطعم بنجاح.",
      });
    }

    // Keep invitation redirects environment-specific. Production retains its
    // existing URL unless an explicit Supabase function secret overrides it.
    const ownerRedirectTo = Deno.env.get("OWNER_INVITE_REDIRECT_URL") ??
      "https://pager-order.vercel.app/owner.html";
    let redirectUrl: URL;
    try {
      redirectUrl = new URL(ownerRedirectTo);
    } catch {
      return respond({ error: "OWNER_INVITE_REDIRECT_URL must be a valid HTTPS URL" }, 500);
    }
    if (redirectUrl.protocol !== "https:" || redirectUrl.username || redirectUrl.password) {
      return respond({ error: "OWNER_INVITE_REDIRECT_URL must be a valid HTTPS URL" }, 500);
    }

    const inviteResult = await adminClient.auth.admin.generateLink({
      type: "invite",
      email,
      options: {
        redirectTo: redirectUrl.toString(),
      },
    });
    const invitation = inviteResult.data;
    const inviteError = inviteResult.error;

    if (inviteError) {
      return respond({ error: inviteError.message }, 409);
    }
    if (!invitation?.user || !invitation?.properties?.action_link) {
      return respond({ error: "Could not create an invitation link" }, 400);
    }

    const { error: staffError } = await adminClient.from("staff").upsert({
      user_id: invitation.user.id,
      restaurant_id: restaurantId,
      role: "owner",
    }, { onConflict: "user_id,restaurant_id" });

    if (staffError) {
      await adminClient.auth.admin.deleteUser(invitation.user.id);
      return respond({ error: "Could not link owner to restaurant: " + staffError.message }, 500);
    }

    return respond({
      success: true,
      message: "Owner invitation link created",
      invite_url: invitation.properties.action_link,
    });
  } catch (error) {
    return respond({
      error: error instanceof Error ? error.message : "Unexpected server error",
    }, 500);
  }
});
