# Raneen Menu Import — Review UI Contract

Status: design contract only. This document does not define database columns, Storage policies, RPC names, or an OCR provider.

## Scope
The owner review screen is an isolated draft workflow. It must not change the live menu until the owner explicitly confirms the reviewed rows.

## Screen states
1. **Idle** — explain supported inputs (menu photo, price-board photo, PDF); show file picker.
2. **Validating** — show progress while checking the selected file. Reject unsupported formats and files outside limits returned by the server.
3. **Extracting** — show a clear processing state; prevent duplicate submissions for the same active request.
4. **Review required** — display all extracted rows, including uncertain rows. Do not silently hide rows with missing fields.
5. **Ready to confirm** — enabled only when every row selected for import has a non-empty name, a valid category choice, and a clearly reviewed non-negative price.
6. **Importing** — disable repeated confirmation and show progress.
7. **Completed / partial failure / failed** — report the actual server result. Never claim that rows were saved unless the server confirms it.

## Draft row contract
The UI may consume a normalized draft object with these logical fields (transport shape is provisional):
- `row_id`: stable identifier for editing within the current draft.
- `category_label`: extracted category text, if present.
- `item_name`: extracted item name.
- `description`: optional extracted description.
- `price_text`: original extracted price text, retained for transparency.
- `price_value`: parsed numeric value only when parsing is unambiguous; otherwise null.
- `review_status`: one of `clear`, `needs_review`, or `unreadable`.
- `source_hint`: optional page/region reference for helping the owner locate the text.

These are UI-level logical names, not claims about the existing Supabase schema. The server contract must be finalized after the schema/RLS/Storage audit.

## Review behavior
- Keep the original extracted text visible when a price is uncertain.
- Never infer a missing price, currency, category, or item name.
- Allow the owner to edit, remove, or add draft rows before confirmation.
- Allow mapping an extracted category to an existing category or entering a new category label; final category creation/mapping is server-validated.
- Clearly distinguish rows that will be imported from rows the owner removed.
- Preserve the current live menu; import is additive by default.
- If a possible duplicate is detected, flag it for owner review; do not auto-merge or overwrite.
- Confirmation must summarize the number of categories and items to be added.

## Validation rules
- Trim whitespace but preserve the owner's Arabic spelling and punctuation.
- Reject empty item names.
- A price must be explicitly reviewed and parse to a finite, non-negative number before import.
- Do not parse ambiguous separators or guess decimal placement; ask the owner to correct the value.
- Escape extracted text before rendering it in HTML.
- Treat every OCR field as untrusted input.

## Accessibility and mobile behavior
- Use Arabic RTL labels and controls.
- Keep row editing usable on narrow phone screens; avoid wide tables.
- Associate labels with inputs and expose validation messages next to the affected field.
- Do not rely on color alone to communicate review status.
- Keep the original file available for preview during review, subject to the temporary-file expiry policy.

## Acceptance checks
- Valid image and PDF files reach the review state without changing the live menu.
- Unsupported/oversized files are rejected with a clear message.
- Unreadable or missing prices remain blank/unconfirmed and block import for those rows.
- Editing a row updates only the draft.
- Removing a row removes it only from the draft.
- Closing or abandoning the review does not alter existing categories or items.
- Import happens only after an explicit owner confirmation.
- Server-side authorization is checked again at import time.
- A repeated confirm action cannot create duplicate rows.
- The existing customer menu, cashier flow, cashier-only mode, and order tracking remain unchanged.

## Blocking dependencies
Before wiring upload, OCR, or final import to Supabase, obtain the complete read-only audit output for:
- column names and data types for restaurants, menu_categories, menu_items, branches, and staff;
- RLS enablement and policies for those tables;
- Storage buckets, policies, size limits, and MIME restrictions;
- relevant RPC/function signatures and constraints.

No production migration, Storage change, Edge Function deployment, or Vercel deployment is authorized by this design document.
