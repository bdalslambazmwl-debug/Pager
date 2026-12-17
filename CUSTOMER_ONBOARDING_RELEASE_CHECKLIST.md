# Pager customer onboarding release checklist

This branch is based on the currently working `main` branch. It is a preparation track only; it must not be deployed to Production until every gate below is verified.

## Product behavior already manually verified
- Online orders + cashier: customer order reaches cashier, cashier marks it ready, customer can stop the ready alert, and collection completes.
- Cashier-only: cashier enters the POS invoice number, creates a QR tracking link, marks the order ready, and the customer can complete collection.
- Preserve these working flows while adding onboarding.

## New restaurant onboarding
- Create a restaurant with a unique slug and an initial owner account.
- Create branches under that restaurant.
- Assign staff and cashier accounts to exactly one restaurant and the intended branch.
- Enforce the selected restaurant mode: online orders + cashier OR cashier-only.
- Keep cashier-only out of the public menu/order creation path.
- Ensure each customer QR token can read only its own order status and the intended public review link.
- Ensure reports, menus, staff, branches, and orders are tenant-scoped.

## Security and data checks
- Review every existing RLS policy on restaurants, branches, staff, menu tables, orders, order_items, subscriptions, and payment tables. Remember permissive policies combine with OR.
- Verify RPC ownership, SECURITY DEFINER search_path, grants/revokes, and input validation.
- Verify cashier branch membership on every read/write path, including order_items and status transitions.
- Confirm no service-role secret is exposed in browser files or logs.
- Treat old demo restaurants as test data; do not bulk-delete or repurpose them during onboarding work.

## Staging-only release gates
1. Run the read-only pre-migration audit and review its complete output.
2. Create an encrypted Staging backup and verify its artifact/checksum.
3. Restore that backup into the disposable test database and record a successful restore test.
4. Apply migrations to Staging only after reviewing the audit and backup.
5. Run the post-migration audit.
6. Test owner creation/login, cashier creation/login, two branches, cross-branch denial, cross-restaurant denial, both restaurant modes, QR status, review URL, and reports.
7. Verify Vercel domains and the exact host-to-Supabase routing in `config.js`.
8. Set the Staging GitHub Actions secret `RANEEN_STAGING_OWNER_REDIRECT_URL` to the approved HTTPS Staging owner-page URL before running the owner-invitation deployment workflow; verify that URL is also an allowed Supabase Auth redirect.
9. Confirm all relevant GitHub Actions checks pass on the final candidate commit.

## Production gate
No Production SQL, Edge Function deployment, configuration change, merge, or release is authorized by this checklist. Require a separate explicit approval after all Staging gates pass.
