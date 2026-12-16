import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const isAllowedPushEndpoint = (raw: string): boolean => {
  if (raw.length > 2048) return false;
  try {
    const url = new URL(raw);
    const allowedHosts = new Set([
      "fcm.googleapis.com",
      "updates.push.services.mozilla.com",
      "web.push.apple.com",
    ]);
    return url.protocol === "https:" &&
      !url.username &&
      !url.password &&
      (!url.port || url.port === "443") &&
      !url.hash &&
      allowedHosts.has(url.hostname.toLowerCase());
  } catch {
    return false;
  }
};

Deno.serve(async (req: Request) => {
  const respond = (body: Record<string, unknown>, status = 200) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });

  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return respond({ error: "Method not allowed" }, 405);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const readKey = (raw: string | undefined) => {
    if (!raw) return "";
    try {
      const parsed = JSON.parse(raw);
      return typeof parsed === "string" ? parsed : parsed.default ?? "";
    } catch {
      return raw;
    }
  };
  const serviceRoleKey = readKey(
    Deno.env.get("SUPABASE_SECRET_KEYS") ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")
  );
  if (!supabaseUrl || !serviceRoleKey) {
    return respond({ error: "Server configuration is incomplete" }, 500);
  }

  try {
    const payload = await req.json();
    const token = typeof payload?.token === "string" ? payload.token : "";
    const subscription = payload?.subscription;

    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(token)) {
      return respond({ error: "Invalid order token" }, 400);
    }

    const endpoint = typeof subscription?.endpoint === "string" ? subscription.endpoint : "";
    const keys = subscription?.keys;
    if (
      !isAllowedPushEndpoint(endpoint) ||
      typeof keys?.p256dh !== "string" ||
      typeof keys?.auth !== "string"
    ) {
      return respond({ error: "Invalid push subscription" }, 400);
    }

    const adminFetch: typeof fetch = (input, init) => {
      const headers = new Headers(init?.headers);
      if (serviceRoleKey.startsWith("sb_secret_")) headers.delete("Authorization");
      return fetch(input, { ...init, headers });
    };
    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { fetch: adminFetch },
    });

    const { data: order, error: orderError } = await admin
      .from("orders")
      .select("id")
      .eq("token", token)
      .maybeSingle();

    if (orderError) {
      console.error("Order lookup failed:", orderError.message, orderError.code);
      return respond({ error: "Could not verify order" }, 500);
    }
    if (!order) return respond({ error: "Order not found" }, 404);

    const { error: saveError } = await admin
      .from("push_subscription_orders")
      .upsert({
        order_id: order.id,
        endpoint,
        subscription,
      }, { onConflict: "order_id,endpoint" });

    if (saveError) {
      console.error("Subscription save failed:", saveError.message, saveError.code, saveError.details);
      return respond({ error: "Could not save notification subscription" }, 500);
    }
    return respond({ success: true });
  } catch {
    return respond({ error: "Invalid request" }, 400);
  }
});
