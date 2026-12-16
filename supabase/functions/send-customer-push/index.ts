import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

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

  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return respond({ error: "Method not allowed" }, 405);
  }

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
  const serviceKey = readKey(
    Deno.env.get("SUPABASE_SECRET_KEYS") ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")
  );
  const publicKey = Deno.env.get("VAPID_PUBLIC_KEY");
  const privateKey = Deno.env.get("VAPID_PRIVATE_KEY");
  const subject = Deno.env.get("VAPID_SUBJECT");

  if (!supabaseUrl || !serviceKey || !publicKey || !privateKey || !subject) {
    return respond({ error: "Server configuration is incomplete" }, 500);
  }

  const authorization = req.headers.get("Authorization") || "";
  const jwt = authorization.replace(/^Bearer\s+/i, "");

  if (!jwt) {
    return respond({ error: "Authentication required" }, 401);
  }

  const adminFetch: typeof fetch = (input, init) => {
    const headers = new Headers(init?.headers);
    if (serviceKey.startsWith("sb_secret_")) headers.delete("Authorization");
    return fetch(input, { ...init, headers });
  };
  const admin = createClient(supabaseUrl, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { fetch: adminFetch },
  });

  try {
    const { data: authData, error: authError } =
      await admin.auth.getUser(jwt);

    if (authError || !authData.user) {
      return respond({ error: "Invalid session" }, 401);
    }

    const payload = await req.json();
    const orderId =
      typeof payload?.order_id === "string" ? payload.order_id : "";

    if (
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(orderId)
    ) {
      return respond({ error: "Invalid order ID" }, 400);
    }

    const { data: staffRows, error: staffError } = await admin
      .from("staff")
      .select("restaurant_id, role, branch_id")
      .eq("user_id", authData.user.id)
      .eq("role", "cashier");

    if (staffError) {
      return respond({ error: "Could not verify staff access" }, 500);
    }

    if (!staffRows || staffRows.length === 0) {
      return respond({ error: "Not authorized" }, 403);
    }

    const { data: order, error: orderError } = await admin
      .from("orders")
      .select("id, restaurant_id, branch_id, number, token, status, push_notified_at")
      .eq("id", orderId)
      .maybeSingle();

    if (orderError) {
      return respond({ error: "Could not load order" }, 500);
    }

    if (!order) {
      return respond({ error: "Order not found" }, 404);
    }

    const belongsToStaff = staffRows.some(
      (staff) => staff.restaurant_id === order.restaurant_id &&
        staff.branch_id === order.branch_id
    );

    if (!belongsToStaff) {
      return respond({ error: "Not authorized for this restaurant" }, 403);
    }

    if (order.status !== "ready") {
      return respond({ error: "Order is not ready" }, 409);
    }

    if (order.push_notified_at) {
      return respond({ success: true, already_notified: true });
    }

    const claimTime = new Date().toISOString();

    const { data: claimed, error: claimError } = await admin
      .from("orders")
      .update({ push_notified_at: claimTime })
      .eq("id", order.id)
      .eq("status", "ready")
      .is("push_notified_at", null)
      .select("id")
      .maybeSingle();

    if (claimError) {
      return respond({ error: "Could not prepare notification" }, 500);
    }

    if (!claimed) {
      return respond({ success: true, already_notified: true });
    }

    const resetClaim = async () => {
      await admin
        .from("orders")
        .update({ push_notified_at: null })
        .eq("id", order.id)
        .eq("push_notified_at", claimTime);
    };

    try {
      const { data: subscriptions, error: subscriptionsError } = await admin
        .from("push_subscription_orders")
        .select("id, endpoint, subscription")
        .eq("order_id", order.id);

      if (subscriptionsError) {
        await resetClaim();
        return respond({ error: "Could not load subscriptions" }, 500);
      }

      if (!subscriptions || subscriptions.length === 0) {
        await resetClaim();
        return respond({ success: false, message: "No subscriptions found" });
      }

      webpush.setVapidDetails(subject, publicKey, privateKey);

      // Use an operator-configured customer app origin, never the caller's Origin
      // header. This prevents notification clicks from being redirected to an
      // arbitrary Vercel deployment controlled by another party.
      const configuredCustomerOrigin =
        Deno.env.get("CUSTOMER_APP_ORIGIN") || "https://pager-order.vercel.app";
      let customerOrigin = "https://pager-order.vercel.app";
      try {
        const parsedOrigin = new URL(configuredCustomerOrigin);
        if (
          parsedOrigin.protocol === "https:" &&
          !parsedOrigin.username &&
          !parsedOrigin.password &&
          parsedOrigin.pathname === "/" &&
          !parsedOrigin.search &&
          !parsedOrigin.hash
        ) {
          customerOrigin = parsedOrigin.origin;
        }
      } catch (_) {}
      const trackingUrl =
        customerOrigin + "/o.html?t=" + encodeURIComponent(order.token);

      const message = JSON.stringify({
        title: "طلبك جاهز من Pager",
        body: `طلبك رقم ${order.number} جاهز للاستلام.`,
        url: trackingUrl,
        tag: `pager-order-${order.id}`,
      });

      let sentCount = 0;

      for (const item of subscriptions) {
        try {
          const storedEndpoint =
            typeof item.endpoint === "string" ? item.endpoint : "";
          const subscriptionEndpoint =
            typeof item.subscription?.endpoint === "string"
              ? item.subscription.endpoint
              : "";
          if (
            !isAllowedPushEndpoint(storedEndpoint) ||
            subscriptionEndpoint !== storedEndpoint
          ) {
            console.error("Skipped invalid push endpoint for subscription:", item.id);
            continue;
          }

          await webpush.sendNotification(
            item.subscription,
            message,
            { TTL: 86400, urgency: "high" }
          );
          sentCount++;
        } catch (pushError) {
          const status = (pushError as { statusCode?: number }).statusCode;

          if (status === 404 || status === 410) {
            await admin
              .from("push_subscription_orders")
              .delete()
              .eq("id", item.id);
          }

          console.error("Push delivery failed:", status || "unknown");
        }
      }

      if (sentCount === 0) {
        await resetClaim();
        return respond({ success: false, message: "No notification delivered" }, 502);
      }

      return respond({ success: true, sent: sentCount });
    } catch (error) {
      await resetClaim();
      console.error("Notification process failed:", error);
      return respond({ error: "Notification process failed" }, 500);
    }
  } catch (error) {
    console.error("Request failed:", error);
    return respond({ error: "Invalid request" }, 400);
  }
});
