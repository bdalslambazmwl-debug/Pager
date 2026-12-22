# Raneen Menu Import — image draft contract

This contract defines the browser/server boundary only. It does not prescribe database table names or storage policies.

## 1. Create an image draft

Accept exactly one menu photo from a phone camera or gallery.

Allowed formats: image/jpeg, image/png, image/webp. PDF and other document formats are not supported.

Example request metadata:

```json
{
  "restaurant_id": "authenticated restaurant UUID",
  "source": {
    "kind": "image",
    "file_name": "menu.jpg",
    "mime_type": "image/jpeg",
    "size_bytes": 123456
  },
  "locale": "ar"
}
```

The server must independently verify authentication, restaurant access, actual file signature, MIME type, size, and image dimensions. The restaurant ID is a request hint, not proof of authorization. Source images must not be placed in the existing public menu-images or raneen-posts buckets.

## 2. Draft response

```json
{
  "draft_id": "opaque draft identifier",
  "status": "needs_review",
  "source": { "kind": "image" },
  "items": [
    {
      "row_id": "opaque row identifier",
      "category_name": "المشروبات",
      "name": "قهوة",
      "description": null,
      "price": 12,
      "confidence": {
        "name": "high",
        "price": "high",
        "category": "medium"
      },
      "warnings": []
    }
  ],
  "summary": {
    "total_rows": 1,
    "ready_rows": 1,
    "needs_review_rows": 0
  }
}
```

Identifiers are illustrative. Confidence is only an extraction hint. Missing or ambiguous prices must be null, never inferred.

## 3. Review and confirmation

- Name is required and trimmed after review.
- Price must be a finite, non-negative number after owner review.
- Category may be selected from existing categories or explicitly created at confirmation.
- Description is optional plain text.
- OCR-derived text is rendered as text, never HTML.
- Duplicate-looking rows are flagged, not silently removed.
- No row is written to public menu tables until the owner explicitly confirms.

Confirmation must re-check the authenticated user's restaurant permissions and management mode, validate all rows in one transaction, and be idempotent.

## 4. Error codes

Suggested stable codes: UNAUTHENTICATED, RESTAURANT_ACCESS_DENIED, UNSUPPORTED_FILE_TYPE, FILE_TOO_LARGE, INVALID_IMAGE, TEXT_NOT_RECOGNIZED, DRAFT_EXPIRED, ROW_VALIDATION_FAILED, CATEGORY_NOT_FOUND, ALREADY_CONFIRMED, TEMPORARY_PROVIDER_ERROR.

Do not return provider secrets, stack traces, or private source URLs to the browser.

## 5. Lifecycle and privacy

Draft states: processing, needs_review, confirmed, failed, expired.

Use a private, short-lived image intake path. Define retention and cleanup before release. Log safe status/error codes, not source photos or unnecessary extracted data.

## 6. Release gates

The read-only Supabase audit confirms the current menu columns and existing public image buckets, but does not define a private import path or import RPC. Do not implement database persistence, storage policies, migrations, or Edge Function database calls until their authorization and schema are designed and reviewed.

Keep the feature isolated from live ordering, cashier screens, reports, and cashier-only behavior.
