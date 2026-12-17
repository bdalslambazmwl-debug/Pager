# Pager Development Workflow

## One source of truth
- `main` is the only production source. Do not develop directly on `main`.
- `release/customer-onboarding-from-main` is the single active work branch for the current onboarding work.
- Do not create parallel `release`, `staging`, or miscellaneous branches for the same task.
- The old `release/raneen-production-prep` branch is reference-only. Never merge it wholesale.

## Small feature cycle
1. Pick exactly one feature or tightly related fix.
2. Inspect the current `main` implementation and the active work branch before editing.
3. Make the smallest change possible on the active work branch.
4. Run available checks and review the exact diff. If a check cannot be run, say so explicitly.
5. Keep the change in a pull request to `main`; do not merge until the change is reviewed and its required tests pass.
6. After merge, update the active work branch from the new `main` before starting the next feature.

## Production safety
- Never run production SQL, migrations, data cleanup, or deploy production functions without explicit approval.
- Test database changes on Staging first; provide read-only audits before proposing mutations.
- Never claim a feature, backup, restore, or deployment is verified unless the corresponding check actually ran and its result was inspected.
- Keep customer data and existing demo data intact unless a separately approved, scoped change requires otherwise.

## Current scope
The active work item is customer onboarding: restaurant and owner creation, branch and cashier assignment, tenant isolation, both operating modes, and the required tests. Work through these as separate small changes, not one large merge.
