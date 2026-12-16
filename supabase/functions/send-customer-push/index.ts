// Customer push notifications were retired by product decision.
// This endpoint intentionally performs no subscription reads or writes and
// never sends a notification. Deploy this disabled handler to retire any
// previously deployed implementation.
Deno.serve((req: Request) => {
  const headers = {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
    "Content-Type": "application/json",
  };
  if (req.method === "OPTIONS") return new Response("ok", { headers });
  return new Response(
    JSON.stringify({ error: "Customer notifications are disabled." }),
    { status: 410, headers },
  );
});
