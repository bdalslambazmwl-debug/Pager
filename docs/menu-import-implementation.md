# Raneen Menu Import — implementation notes

This feature must remain additive and isolated from the live ordering flow.

## Required user flow
- Accept one menu photo, a price-board photo, or a PDF.
- Create an import draft tied to the authenticated restaurant owner.
- Extract text into a structured candidate list; OCR output is untrusted input.
- Show every candidate row for review: category, item name, description, price, and review status.
- Mark uncertain/missing values for correction; never guess prices.
- Only an explicit owner confirmation may create menu categories/items.
- Preserve existing menu items. No automatic replacement or destructive cleanup.

## Proposed architecture (pending schema audit)
1. Private Storage bucket for source files with strict size/MIME limits and owner-folder authorization.
2. Edge Function verifies the caller and restaurant ownership, reads the private object, invokes the selected OCR provider using server-side secrets, and returns normalized draft JSON.
3. Draft rows remain isolated from public menu tables until owner confirmation.
4. A separate authenticated commit RPC validates ownership, required fields, numeric non-negative prices, and category mapping, then inserts only confirmed rows in one transaction.
5. Add cleanup/expiry for abandoned source files and drafts.

## Security and correctness gates
- Never expose OCR provider credentials in browser code or config.js.
- Do not trust client-supplied restaurant IDs without an ownership check.
- Validate actual file type, size, page count, and image dimensions server-side.
- Treat OCR text as untrusted; escape it in the UI and validate all numeric values.
- Do not create or overwrite categories/items during OCR.
- Keep the existing customer ordering and cashier-only behavior unchanged.
- No production migration, storage bucket, function deployment, or Vercel deployment is authorized by this feature branch.

## Current blocker
The repository migrations do not fully define the current production menu schema/RLS/Storage setup. The read-only audit query in `docs/audit-menu-import-schema.sql` must be run against the target Supabase project before writing a migration or Edge Function. This avoids guessing column names, policies, and RPC contracts.

## OCR provider decision
Choose the provider only after confirming current pricing, regional availability, supported PDF/image formats, retention terms, and Arabic text accuracy. Keep provider-specific code behind a server-side adapter so it can be changed without changing the owner review UI.
