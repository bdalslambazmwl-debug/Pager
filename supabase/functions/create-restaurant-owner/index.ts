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
  const publishableKeysRaw = Deno.env.get("SUPABASE_PUBLISHABLE_KEYS");
  const secretKeysRaw = Deno.env.get("SUPABASE_SECRET_KEYS");
  const authorization = req.headers.get("Authorization");

  let publishableKey = "";
  let secretKey = "";
  try {
    publishableKey = publishableKeysRaw
      ? JSON.parse(publishableKeysRaw).default ?? ""
      : "";
    secretKey = secretKeysRaw
      ? JSON.parse(secretKeysRaw).default ?? ""
      : "";
  } catch {
    return respond({ error: "Supabase API keys are not valid JSON" }, 500);
  }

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
      headers.delete("Authorization");
      return fetch(input, { ...init, headers });
    };
    const adminClient = createClient(supabaseUrl, secretKey, {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { fetch: adminFetch },
    });

    const { data: restaurant, error: restaurantError } = await adminClient
      .from("restaurants")
      .select("id")
      .eq("id", restaurantId)
      .maybeSingle();

    if (restaurantError) {
      console.error("Restaurant lookup failed", {
        restaurantId,
        message: restaurantError.message,
        code: restaurantError.code,
      });
      return respond({
        error: "Restaurant lookup failed",
        details: restaurantError.message,
        code: restaurantError.code,
      }, 500);
    }

    if (!restaurant) {
      console.error("Restaurant does not exist in the function project", {
        restaurantId,
        supabaseUrl,
      });
      return respond({
        error: "Restaurant not found in the function's Supabase project",
        restaurant_id: restaurantId,
      }, 404);
    }

    // Create an invitation URL without sending email. If this account was
    // created by an earlier invitation attempt, issue a magic link instead.
    let invitation;
    let inviteError;
    let createdNewUser = false;

    const inviteResult = await adminClient.auth.admin.generateLink({
      type: "invite",
      email,
      options: {
        redirectTo: "https://pager-order-git-feature-restaurant-operating-modes-pager5.vercel.app/owner.html",
      },
    });
    invitation = inviteResult.data;
    inviteError = inviteResult.error;
    createdNewUser = !inviteError;

    if (inviteError && /already registered|already been registered|user already/i.test(inviteError.message)) {
      const magicResult = await adminClient.auth.admin.generateLink({
        type: "magiclink",
        email,
        options: {
          redirectTo: "https://pager-order-git-feature-restaurant-operating-modes-pager5.vercel.app/owner.html",
        },
      });
      invitation = magicResult.data;
      inviteError = magicResult.error;
    }

    if (inviteError || !invitation?.user || !invitation?.properties?.action_link) {
      return respond({
        error: inviteError?.message || "Could not create an invitation link",
      }, 400);
    }

    const { error: staffError } = await adminClient.from("staff").upsert({
      user_id: invitation.user.id,
      restaurant_id: restaurantId,
      role: "owner",
    }, { onConflict: "user_id,restaurant_id" });

    if (staffError) {
      if (createdNewUser) {
        await adminClient.auth.admin.deleteUser(invitation.user.id);
      }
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
