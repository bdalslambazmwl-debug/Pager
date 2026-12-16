# Customer background notifications — staging setup

This feature is wired in the integration branch only. It is not deployed to production.

## Required Supabase Edge Function secrets

Set these in the Supabase staging project's Edge Function Secrets. Never commit them to GitHub or paste them into chat:

- `VAPID_PUBLIC_KEY` — public Web Push application-server key.
- `VAPID_PRIVATE_KEY` — matching private key; keep confidential.
- `VAPID_SUBJECT` — a valid contact URI, preferably the service's support mailto address or HTTPS URL.
- `CUSTOMER_APP_ORIGIN` — the exact HTTPS origin of the customer-facing Pager app for this environment (for example, the staging app origin). Do not include a path, query, or fragment. If omitted, notification links use `https://pager-order.vercel.app`.

Supabase normally provides `SUPABASE_URL` and the service-role credential to Edge Functions. The functions support the current `SUPABASE_SECRET_KEYS` environment as well as the legacy `SUPABASE_SERVICE_ROLE_KEY`.

## Staging deployment

The workflow `.github/workflows/deploy-customer-push-staging.yml` is manual-only and targets only project `kzgwggoiymsuyypgpbcf`. It requires the exact confirmation phrase `DEPLOY-STAGING` and the GitHub Actions secret `SUPABASE_ACCESS_TOKEN`. A normal push or commit message does not deploy these functions.

Before deploying the functions, review and apply the additive migration `20261216100000_customer_push_multi_order_subscriptions.sql` to the staging database. It creates `push_subscription_orders`, copies existing order subscriptions from `push_subscriptions`, and leaves the old table untouched. Then configure the VAPID secrets and explicitly run the manual staging deployment workflow. Do not run it until the migration and secret configuration have been reviewed. The customer order page then registers `/sw.js`, requests notification permission, subscribes the browser, and saves the subscription for the order token. When a cashier marks an order ready, the cashier page calls the sender function.

## Important limits

- Background delivery depends on browser support, notification permission, network connectivity, and Android/browser battery and notification settings.
- The operating system controls notification sound. Web Push cannot guarantee a continuous repeating audio alarm after the page is closed.
- Force-stopping the browser, disabling notifications, or battery restrictions can prevent delivery.
- The local in-page sound remains separate and only works while the page is active and the browser allows audio.

## Before production

Run an end-to-end test on staging with a real Android device: subscribe from the QR page, close or background the browser, mark the order ready from the cashier, verify the notification arrives, tap it, then test the stop-alert control. Do not merge this feature to `main` until that test passes.
