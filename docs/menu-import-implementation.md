# Raneen Menu Import — implementation notes

## Current prototype status

The current feature-branch UI uses Tesseract.js with Arabic language data in the browser as a review prototype. It does not yet implement the private server-side intake/OCR architecture described below. The selected photo is processed locally in the browser and is not uploaded to Supabase Storage. OCR lines without a clearly parsed trailing price remain visible with a blank price and a manual-review warning; headings or unrelated lines may also appear as candidates. Treat every extracted value as untrusted and verify it against the photo.

This prototype is not production-ready until it is tested with representative Arabic menu photos and the private server-side design is implemented and reviewed.

Image-only scope: the owner selects a menu photo from a phone camera or gallery. PDF is out of scope.

## Owner flow
1. Select one JPG, PNG, or WebP photo.
2. Validate the actual image type, size, and dimensions.
3. Extract candidate text using an Arabic-capable OCR service.
4. Show editable rows: category, item name, description, price, and review warnings.
5. Require the owner to review and explicitly confirm before creating menu rows.

Never infer an unclear price. Keep it blank and flag it for correction. OCR output is untrusted input.

## Safe architecture
- Do not upload source photos to the existing public menu-images or raneen-posts buckets. Both are public.
- Design a separate private, short-lived image intake path with authenticated owner authorization and a strict image-only allowlist.
- Keep OCR credentials server-side. The browser must never contain provider secrets.
- Keep extracted rows in an isolated draft; do not write to menu_categories or menu_items during extraction.
- On explicit confirmation, re-check user, restaurant, and management-mode permissions, validate every row, and insert confirmed rows transactionally and idempotently.
- Imports are additive. Never replace or delete existing categories/items automatically.

## Verified schema mapping
- Category: restaurant_id, name, sort_order, is_active.
- Item: restaurant_id, category_id, name, description, price, image_url, is_available, sort_order.

Use the actual existing category/item schema and current application conventions. Do not guess omitted defaults or write policies.

## Release and safety gates
- OCR failures must not write to public menu tables.
- Escape OCR text in the review UI and validate prices as finite, non-negative numeric values.
- Mark duplicate-looking rows for review; do not silently deduplicate.
- Preserve customer ordering, menu QR view-only mode, cashier-only mode, cashier screens, and reports.
- No Supabase migration, Storage change, Edge Function deployment, Vercel deployment, merge, or production release is authorized by this feature branch.
