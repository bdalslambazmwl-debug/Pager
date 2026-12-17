# Onboarding implementation review

## Baseline and scope

- The implementation branch for this work is based on `main`, not the divergent `release/raneen-production-prep` branch.
- Do not merge the old preparation branch wholesale.
- No production database migration, Edge Function deployment, or production-site change is authorized by this review.

## What already exists on main

- Platform admin can create a restaurant and select `online_cashier` or `cashier_only`.
- Platform admin UI already contains an owner-invitation flow calling `create-restaurant-owner`.
- The current owner dashboard already supports branches, menu management, Google review URL, reports, and order history.
- User-tested customer QR/order status flow is already working on the current production site.

## Useful additions found on the preparation branch

- `cashier_accounts` registry and cashier username login.
- Cashier management Edge Function and branch-scoped cashier operations.
- Cashier-only invoice/QR server-side RPC and stricter branch-scoped RLS.
- `management_mode` to distinguish self-service from platform-managed restaurants.

These are candidates for selective porting only, after schema and runtime checks.

## Blocking review findings

1. **Legacy cashier migration needs an explicit mapping plan.**
   `20261211100000_raneen_production_cashier_foundation.sql` adds `staff.branch_id`, then intentionally aborts if any existing cashier row has a null branch. Since a newly added column starts null for existing rows, any legacy cashier rows will stop the migration until each is explicitly mapped. Do not guess a branch or run this migration against production.

2. **Owner cashier-management entry point is hidden.**
   In the preparation branch's `owner.html`, `applyManagementModeUI()` hides `cashierHeading` and `cashierManagementSection` unconditionally. The owner-facing link therefore cannot be used from the normal owner dashboard, even though `cashiers.html` and owner authorization paths exist. This must be corrected and tested before claiming owners can manage their own cashiers.

3. **Cashier sign-in needs abuse protection review.**
   `cashier-auth` performs username/password sign-in but no application-level throttling is visible in the function. Confirm platform-level Auth rate limits and add suitable protection/monitoring before public onboarding.

4. **Invitation redirect domain must be verified.**
   `create-restaurant-owner` generates invitations with a hard-coded redirect to `https://restaurant-order-pager.vercel.app/owner.html`. Confirm that this exact domain is an approved Auth redirect and the intended customer-facing domain before deployment.

5. **Backup and restore are not yet proven operational.**
   Workflow definitions exist on the preparation branch, but no successful current backup artifact and restore test have been evidenced. A workflow file alone is not proof of recoverability.

## Read-only preflight artifact

- Added `supabase/audits/onboarding_preflight_read_only.sql` to inspect table/column presence, RLS flags, policies, constraints, security-function metadata, restaurant modes, and legacy cashier branch-mapping counts. It is a single read-only query and avoids assuming that the proposed `cashier_accounts` table already exists.
- This file has not been run against any Supabase project; its output still needs to be reviewed on Staging first.

## Next safe implementation sequence

1. Confirm the exact production and staging schemas read-only, especially existing cashier staff rows and branch assignments.
2. Design an explicit per-cashier branch mapping step for any legacy accounts; migration must fail closed if mapping is incomplete.
3. Port cashier-management UI and APIs selectively onto this main-based branch, fixing owner access and validating every action against the authenticated restaurant role.
4. Run static checks and deploy only to Staging after verifying its project ref and secrets.
5. Test a new restaurant end-to-end: owner invitation, owner login, branches, cashier creation/login, branch isolation, both operating modes, customer QR, reports, and subscription behavior.
6. Verify a fresh encrypted backup and a restore test before considering production rollout.
7. Request separate explicit approval before any production migration or deployment.

## Current status

This is a source review and implementation gate, not a claim that onboarding is complete. No production data or live site was changed by this review.
