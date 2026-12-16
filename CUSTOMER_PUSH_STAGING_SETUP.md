# Customer background notifications — staging setup

This feature is wired in the integration branch only. It is not deployed to production.

## Required Supabase Edge Function secrets

Set these in the Supabase staging project's Edge Function Secrets. Never commit them to GitHub or paste them into chat:

- `VAPID_PUBLIC_KEY` — public Web Push application-server key.
- `VAPID_PRIVATE_KEY` — matching private key; keep confidential.
- `VAPID_SUBJECT` — a valid contact URI, preferably the service's support mailto address or HTTPS URL.

Supabase normally provides `SUPABASE_URL` and the service-role credential to Edge Functions. The functions support the current `SUPABASE_SECRET_KEYS` environment as well as the legacy `SUPABASE_SERVICE_ROLE_KEY`.

## Staging deployment

The workflow `.github/workflows/deploy-customer-push-staging.yml` targets only project `kzgwggoiymsuyypgpbcf`. A push deploys only when its commit message explicitly contains `[deploy-staging]`; a manual run also requires the confirmation text `DEPLOY-STAGING`. It requires the GitHub Actions secret `SUPABASE_ACCESS_TOKEN`.

After the VAPID secrets are configured, deploy the three functions using that workflow. The customer order page then registers `/sw.js`, requests notification permission, subscribes the browser, and saves the subscription for the order token. When a cashier marks an order ready, the cashier page calls the sender function.

## Important limits

- Background delivery depends on browser support, notification permission, network connectivity, and Android/browser battery and notification settings.
- The operating system controls notification sound. Web Push cannot guarantee a continuous repeating audio alarm after the page is closed.
- Force-stopping the browser, disabling notifications, or battery restrictions can prevent delivery.
- The local in-page sound remains separate and only works while the page is active and the browser allows audio.

## Before production

Run an end-to-end test on staging with a real Android device: subscribe from the QR page, close or background the browser, mark the order ready from the cashier, verify the notification arrives, tap it, then test the stop-alert control. Do not merge this feature to `main` until that test passes.
